//go:build ios || lunabep_standalone

package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	stdfs "io/fs"
	"net"
	"os"
	"syscall"
	"time"
	"unicode/utf8"

	"github.com/ewhauser/gbash"
	"github.com/ewhauser/gbash/fs"
	"github.com/ewhauser/gbash/policy"
)

const shellFileLimit = 64 << 20

type shellRequest struct {
	Script      string
	Arguments   []string
	Environment map[string]string
	Workspace   string
}

type shellResult struct {
	ExitCode  int    `json:"exitCode"`
	Output    string `json:"output"`
	Truncated bool   `json:"truncated"`
	TimedOut  bool   `json:"timedOut"`
	Error     string `json:"error,omitempty"`
}

// The iOS file browser reads the same documents. Keep links out of the
// writable mounts so a document or its parent cannot turn into an alias.
type vaultShellFiles struct{ fs.FileSystem }

func (vaultShellFiles) Symlink(context.Context, string, string) error { return stdfs.ErrPermission }
func (vaultShellFiles) Link(context.Context, string, string) error    { return stdfs.ErrPermission }

func shellMount(point, root string) fs.MountConfig {
	factory := gbash.ReadWriteDirectoryFileSystem(root, gbash.ReadWriteDirectoryOptions{
		MaxFileReadBytes: shellFileLimit,
	}).Factory
	return fs.MountConfig{MountPoint: point, Factory: fs.FactoryFunc(func(ctx context.Context) (fs.FileSystem, error) {
		mount, err := factory.New(ctx)
		if err != nil {
			return nil, err
		}
		return vaultShellFiles{mount}, nil
	})}
}

func newVaultShell(vault, workspace string) (*gbash.Runtime, error) {
	mounts := []fs.MountConfig{shellMount("/vault", vault)}
	cwd := "/vault"
	if workspace != "" {
		mounts = append(mounts, shellMount("/job", workspace))
		cwd = "/job"
	}
	return gbash.New(
		gbash.WithFileSystem(gbash.MountableFileSystem(gbash.MountableFileSystemOptions{
			Base: fs.Memory(), Mounts: mounts,
		})),
		gbash.WithWorkingDir(cwd),
		gbash.WithBaseEnv(map[string]string{"HOME": "/vault", "PS1": "$ ", "LUNA_VAULT": "/vault"}),
		gbash.WithPolicy(policy.NewStatic(&policy.Config{
			Limits:      policy.Limits{MaxFileBytes: shellFileLimit, MaxStdoutBytes: 256 << 10, MaxStderrBytes: 256 << 10},
			SymlinkMode: policy.SymlinkDeny,
		})),
	)
}

func runVaultShell(ctx context.Context, vault string, request shellRequest) shellResult {
	runtime, err := newVaultShell(vault, request.Workspace)
	if err != nil {
		return shellResult{ExitCode: 1, Error: err.Error()}
	}
	result, err := runtime.Run(ctx, &gbash.ExecutionRequest{
		Name: "bash", Script: request.Script, Args: request.Arguments, Env: request.Environment,
		Timeout: 30 * time.Second,
	})
	if result == nil {
		if err == nil {
			err = errors.New("the shell returned no result")
		}
		return shellResult{ExitCode: 1, Error: err.Error()}
	}
	reply := shellResult{ExitCode: result.ExitCode, Output: result.Stdout + result.Stderr,
		Truncated: result.StdoutTruncated || result.StderrTruncated, TimedOut: result.TimedOut}
	if err != nil && !result.TimedOut {
		reply.Error = err.Error()
	}
	return reply
}

//export lunashell_run
func lunashell_run(vault, encoded *C.char, cancellationFD C.int) *C.char {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	fd := int(cancellationFD)
	if err := syscall.SetNonblock(fd, true); err != nil {
		_ = syscall.Close(fd)
		data, _ := json.Marshal(shellResult{ExitCode: 1, Error: err.Error()})
		return C.CString(string(data))
	}
	cancellation := os.NewFile(uintptr(fd), "vault-shell-cancellation")
	defer cancellation.Close()
	go func() {
		var signal [1]byte
		_, _ = cancellation.Read(signal[:])
		cancel()
	}()
	var request shellRequest
	var result shellResult
	if err := json.Unmarshal([]byte(goString(encoded)), &request); err != nil {
		result = shellResult{ExitCode: 1, Error: err.Error()}
	} else {
		result = runVaultShell(ctx, goString(vault), request)
	}
	data, _ := json.Marshal(result)
	return C.CString(string(data))
}

//export lunashell_open
func lunashell_open(vault *C.char) C.int {
	runtime, err := newVaultShell(goString(vault), "")
	if err != nil {
		setLastError(err)
		return -1
	}
	fds, err := syscall.Socketpair(syscall.AF_UNIX, syscall.SOCK_STREAM, 0)
	if err != nil {
		setLastError(err)
		return -1
	}
	syscall.CloseOnExec(fds[0])
	syscall.CloseOnExec(fds[1])
	file := os.NewFile(uintptr(fds[1]), "vault-terminal")
	conn, err := net.FileConn(file)
	_ = file.Close()
	if err != nil {
		_ = syscall.Close(fds[0])
		setLastError(err)
		return -1
	}
	go serveVaultTerminal(runtime, conn)
	return C.int(fds[0])
}

type terminalOutput struct{ net.Conn }

func (out terminalOutput) Write(data []byte) (int, error) {
	normalized := bytes.ReplaceAll(bytes.ReplaceAll(data, []byte("\r\n"), []byte("\n")), []byte("\n"), []byte("\r\n"))
	_ = out.SetWriteDeadline(time.Now().Add(30 * time.Second))
	if _, err := out.Conn.Write(normalized); err != nil {
		return 0, err
	}
	return len(data), nil
}

func serveVaultTerminal(runtime *gbash.Runtime, conn net.Conn) {
	defer conn.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	session, err := runtime.NewSession(ctx)
	out := terminalOutput{conn}
	if err != nil {
		fmt.Fprintln(out, "Couldn’t open the terminal.")
		return
	}
	input, writer := io.Pipe()
	defer input.Close()
	go readVaultTerminal(conn, out, writer, cancel)
	_, err = session.Interact(ctx, &gbash.InteractiveRequest{
		Name: "bash", Stdin: input, Stdout: out, Stderr: out,
	})
	if err != nil && ctx.Err() == nil && !errors.Is(err, io.ErrClosedPipe) {
		fmt.Fprintln(out, err)
	}
}

// Convert the terminal's input into shell lines without changing process-wide
// terminal attributes. The interpreter retains functions, variables and cwd.
func readVaultTerminal(conn net.Conn, out io.Writer, input *io.PipeWriter, cancel context.CancelFunc) {
	defer input.Close()
	defer cancel()
	var line []byte
	var inEscape, controlSequence, wasCR bool
	var buffer [4096]byte
	for {
		n, err := conn.Read(buffer[:])
		for _, key := range buffer[:n] {
			if inEscape {
				inEscape = false
				controlSequence = key == '[' || key == 'O'
				continue
			}
			if controlSequence {
				controlSequence = key < 0x40 || key > 0x7e
				continue
			}
			if key == '\n' && wasCR {
				wasCR = false
				continue
			}
			wasCR = key == '\r'
			switch key {
			case 27:
				inEscape = true
			case 3:
				line = line[:0]
				fmt.Fprintln(out, "^C")
				if _, err := input.Write([]byte("\n")); err != nil {
					return
				}
			case 4:
				if len(line) == 0 {
					return
				}
			case '\r', '\n':
				fmt.Fprintln(out)
				if _, err := input.Write(append(line, '\n')); err != nil {
					return
				}
				line = line[:0]
			case 8, 127:
				if len(line) > 0 {
					_, size := utf8.DecodeLastRune(line)
					line = line[:len(line)-size]
					_, _ = io.WriteString(out, "\b \b")
				}
			default:
				if (key >= ' ' || key == '\t') && len(line) < 64<<10 {
					line = append(line, key)
					_, _ = out.Write([]byte{key})
				}
			}
		}
		if err != nil {
			return
		}
	}
}

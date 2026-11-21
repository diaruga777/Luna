//go:build lunabep_standalone

package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestVaultShellUsesBashAndWritesVaultFiles(t *testing.T) {
	vault, work := t.TempDir(), t.TempDir()
	if err := os.WriteFile(filepath.Join(vault, "old name.txt"), []byte("notes\n"), 0600); err != nil {
		t.Fatal(err)
	}
	result := runVaultShell(context.Background(), vault, shellRequest{
		Script:    `files=("$LUNA_VAULT/old name.txt"); mv "${files[0]}" "$LUNA_VAULT/$1"; cat "$LUNA_VAULT/$1" | tr a-z A-Z > "$LUNA_OUTPUT_1"`,
		Arguments: []string{"new name.txt"}, Workspace: work, Environment: map[string]string{"LUNA_OUTPUT_1": "/job/report.txt"},
	})
	if result.ExitCode != 0 || result.Error != "" {
		t.Fatalf("run: %+v", result)
	}
	if _, err := os.Stat(filepath.Join(vault, "old name.txt")); !os.IsNotExist(err) {
		t.Fatalf("old file was not renamed: %v", err)
	}
	if data, err := os.ReadFile(filepath.Join(work, "report.txt")); err != nil || string(data) != "NOTES\n" {
		t.Fatalf("output = %q, %v", data, err)
	}
}

func TestVaultShellKeepsTheHostOutsideTheMount(t *testing.T) {
	root := t.TempDir()
	vault := filepath.Join(root, "vault")
	if err := os.Mkdir(vault, 0700); err != nil {
		t.Fatal(err)
	}
	private := filepath.Join(root, "private.txt")
	if err := os.WriteFile(private, []byte("private-content"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(private, filepath.Join(vault, "outside")); err != nil {
		t.Fatal(err)
	}
	for _, script := range []string{
		`cat /vault/outside`,
		`cat /vault/../private.txt`,
		`/usr/bin/osascript -e 'return 42'`,
		`curl https://example.invalid`,
	} {
		result := runVaultShell(context.Background(), vault, shellRequest{Script: script})
		if result.ExitCode == 0 || strings.Contains(result.Output, "private-content") {
			t.Fatalf("unexpected result for %s: %+v", script, result)
		}
	}
}

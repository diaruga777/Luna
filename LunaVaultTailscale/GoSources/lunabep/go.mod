// Standalone module for fast local iteration: `go test -tags lunabep_standalone ./...`.
// The C-boundary tests are opt-in (`-tags lunabep_cgo_tests`) because Go's
// test driver cannot link cgo test files in this package-main archive outside
// the libtailscale build.
// The build script copies the Go sources into the libtailscale clone,
// where the same sources compile as extra files of its `package main`.
module lunabep

go 1.26.0

require github.com/ewhauser/gbash v0.0.41

require (
	golang.org/x/crypto v0.56.0 // indirect
	golang.org/x/sys v0.47.0 // indirect
	golang.org/x/term v0.45.0 // indirect
	golang.org/x/text v0.41.0 // indirect
)

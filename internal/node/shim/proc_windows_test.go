//go:build windows

package shim

import (
	"bytes"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
	"unsafe"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"golang.org/x/sys/windows"
)

// Scenario (issue #2364, the Codex review's P1-3 on nested Jobs): the node runs in a Job Object that kills its
// processes when it closes, as an app that carries the node makes. A shim the node starts leaves that Job when the
// Job allows it, as Setsid takes it out of the node's session on Unix, and lives on when the Job closes; a Job that
// allows no breakaway keeps the shim, which ends with it.
func TestTheShimLeavesTheNodesJobWhenItMay(t *testing.T) {
	for _, c := range []struct {
		name      string
		breakaway bool
	}{{"the job allows breakaway", true}, {"the job refuses it", false}} {
		t.Run(c.name, func(t *testing.T) {
			if c.breakaway && !ownJobAllowsBreakaway(t) {
				t.Skip("this test runs in a Job that allows no breakaway")
			}

			job, err := windows.CreateJobObject(nil, nil)
			require.NoError(t, err)

			closed := false
			t.Cleanup(func() {
				if !closed {
					_ = windows.CloseHandle(job)
				}
			})

			limits := windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION{}
			limits.BasicLimitInformation.LimitFlags = windows.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
			if c.breakaway {
				limits.BasicLimitInformation.LimitFlags |= windows.JOB_OBJECT_LIMIT_BREAKAWAY_OK
			}

			_, err = windows.SetInformationJobObject(job, windows.JobObjectExtendedLimitInformation,
				uintptr(unsafe.Pointer(&limits)), uint32(unsafe.Sizeof(limits)))
			require.NoError(t, err)

			// The node: started suspended and put in the Job before it runs, as the app does.
			var out bytes.Buffer

			node := exec.CommandContext(t.Context(), os.Args[0], "shim-test-worker", "breakaway-launcher")
			node.Stdout = &out
			node.SysProcAttr = &syscall.SysProcAttr{CreationFlags: windows.CREATE_SUSPENDED}
			require.NoError(t, node.Start())

			require.NoError(t, node.Process.WithHandle(func(handle uintptr) {
				require.NoError(t, windows.AssignProcessToJobObject(job, windows.Handle(handle)))
				require.NoError(t, resumeWorker(uint32(node.Process.Pid)))
			}))
			require.NoError(t, node.Wait())

			pid, err := strconv.Atoi(strings.TrimSpace(out.String()))
			require.NoError(t, err, out.String())
			t.Cleanup(func() { _ = Kill(pid) })

			require.True(t, Alive(pid))
			require.NoError(t, windows.CloseHandle(job))
			closed = true

			if c.breakaway {
				time.Sleep(500 * time.Millisecond)
				assert.True(t, Alive(pid), "the shim left the node's Job and outlives it")
			} else {
				assert.Eventually(t, func() bool { return !Alive(pid) }, 5*time.Second, 20*time.Millisecond,
					"the shim stayed in the Job and ended with it")
			}
		})
	}
}

var isProcessInJob = windows.NewLazySystemDLL("kernel32.dll").NewProc("IsProcessInJob")

// ownJobAllowsBreakaway says whether this test process's own Job, if it has one, lets its children leave it.
func ownJobAllowsBreakaway(t *testing.T) bool {
	t.Helper()

	var in int32

	r, _, err := isProcessInJob.Call(uintptr(windows.CurrentProcess()), 0, uintptr(unsafe.Pointer(&in)))
	require.NotZero(t, r, "IsProcessInJob: %v", err)

	if in == 0 {
		return true
	}

	var limits windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION
	if err := windows.QueryInformationJobObject(0, windows.JobObjectExtendedLimitInformation,
		uintptr(unsafe.Pointer(&limits)), uint32(unsafe.Sizeof(limits)), nil); err != nil {
		return false
	}

	flags := limits.BasicLimitInformation.LimitFlags

	return flags&(windows.JOB_OBJECT_LIMIT_BREAKAWAY_OK|windows.JOB_OBJECT_LIMIT_SILENT_BREAKAWAY_OK) != 0
}

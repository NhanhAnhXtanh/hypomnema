package memlimit

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/kl3inIT/hypomnema/internal/shared/nodeproto"
)

// Scenario: the workers' slice nests in the slice its name's dashes name, as systemd lays it out
// (systemd.slice(5)), which the shim's own cgroup shows (TestUnifiedPathIsTheCgroupV2Line).
func TestSlicePathNestsByDashes(t *testing.T) {
	t.Parallel()

	assert.Equal(t, "hypomnema.slice/hypomnema-workers.slice", SlicePath(nodeproto.WorkerSlice))
	assert.Equal(t, "a.slice/a-b.slice/a-b-c.slice", SlicePath("a-b-c.slice"))
	assert.Equal(t, "solo.slice", SlicePath("solo.slice"))
}

// Scenario: the workers' slice's use now (issue #2287 part 5) is its cpu.stat usage_usec and its memory.current, which
// a kernel before 5.19 has though it has no memory.peak. A slice systemd has not made yet holds nothing; one whose
// files do not read is an error, never a guess.
func TestSliceUsageReadsCPUAndMemoryNow(t *testing.T) {
	t.Parallel()

	dir := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(dir, "cpu.stat"),
		[]byte("usage_usec 1234567\nuser_usec 1000000\nsystem_usec 234567\n"), 0o600))
	require.NoError(t, os.WriteFile(filepath.Join(dir, "memory.current"), []byte("3221225472\n"), 0o600))

	cpu, memory, err := SliceUsage(dir)
	require.NoError(t, err)
	assert.Equal(t, int64(1234567), cpu)
	assert.Equal(t, int64(3<<30), memory)

	cpu, memory, err = SliceUsage(filepath.Join(dir, "not-yet.slice"))
	require.NoError(t, err)
	assert.Zero(t, cpu)
	assert.Zero(t, memory)

	require.NoError(t, os.Remove(filepath.Join(dir, "memory.current")))
	_, _, err = SliceUsage(dir)
	require.Error(t, err)
}

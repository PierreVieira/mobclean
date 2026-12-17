package scan

import "syscall"

// FreeBytes is the space available on the data volume. On macOS "/" is a sealed
// system snapshot; user files live on /System/Volumes/Data.
func FreeBytes() int64 {
	for _, path := range []string{"/System/Volumes/Data", "/"} {
		var st syscall.Statfs_t
		if syscall.Statfs(path, &st) == nil {
			return int64(st.Bavail) * int64(st.Bsize)
		}
	}
	return 0
}

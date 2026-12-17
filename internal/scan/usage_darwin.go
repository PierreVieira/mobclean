package scan

import (
	"encoding/binary"
	"syscall"
	"unsafe"
)

// getattrlist(2) constants from <sys/attr.h>.
const (
	sysGetattrlist        = 220
	attrBitMapCount       = 5
	attrCmnReturnedAttrs  = 0x80000000
	attrCmnExtPrivateSize = 0x00000008
	attrCmnExtCloneID     = 0x00000100
	attrCmnExtExtFlags    = 0x00000200
	attrCmnExtCloneRefcnt = 0x00001000
	efMayShareBlocks      = 0x1
	fsoptNoFollow         = 0x1
	fsoptAttrCmnExtended  = 0x20
	cloneAttrs            = attrCmnExtPrivateSize | attrCmnExtCloneID | attrCmnExtExtFlags | attrCmnExtCloneRefcnt
)

type attrList struct {
	bitmapCount, reserved            uint16
	common, vol, dir, file, forkattr uint32
}

// readCloneInfo fills in the clone attributes of a file; it leaves cloneInfo
// false where the volume does not report them (not APFS, or an older macOS).
func readCloneInfo(path string, f *fileUsage) {
	al := attrList{bitmapCount: attrBitMapCount, common: attrCmnReturnedAttrs, forkattr: cloneAttrs}
	// u32 length, attribute_set_t (5 x u32), off_t privatesize, u64 cloneid, u64 extflags, u32 refcnt.
	var buf [64]byte
	p, err := syscall.BytePtrFromString(path)
	if err != nil {
		return
	}
	_, _, errno := syscall.Syscall6(sysGetattrlist,
		uintptr(unsafe.Pointer(p)), uintptr(unsafe.Pointer(&al)),
		uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)),
		fsoptNoFollow|fsoptAttrCmnExtended, 0)
	if errno != 0 {
		return
	}
	le := binary.LittleEndian
	// The returned attribute_set_t: commonattr, volattr, dirattr, fileattr, forkattr.
	if le.Uint32(buf[20:])&cloneAttrs != cloneAttrs {
		return
	}
	f.priv = int64(le.Uint64(buf[24:]))
	f.cloneID = le.Uint64(buf[32:])
	f.mayShare = le.Uint64(buf[40:])&efMayShareBlocks != 0
	f.refcnt = le.Uint32(buf[48:])
	f.cloneInfo = true
}

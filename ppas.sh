#!/bin/sh
DoExitAsm ()
{ echo "An error occurred while assembling $1"; exit 1; }
DoExitLink ()
{ echo "An error occurred while linking $1"; exit 1; }
echo Assembling nextpas.core.platform.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.base.o   /tmp/cleanroom/nextpas.core.platform.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.base; fi
rm /tmp/cleanroom/nextpas.core.platform.base.s
echo Assembling nextpas.core.bytes.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.base.o   /tmp/cleanroom/nextpas.core.bytes.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.base; fi
rm /tmp/cleanroom/nextpas.core.bytes.base.s
echo Assembling nextpas.core.simd.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.base.o   /tmp/cleanroom/nextpas.core.simd.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.base; fi
rm /tmp/cleanroom/nextpas.core.simd.base.s
echo Assembling nextpas.core.simd.backend.priority
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.backend.priority.o   /tmp/cleanroom/nextpas.core.simd.backend.priority.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.backend.priority; fi
rm /tmp/cleanroom/nextpas.core.simd.backend.priority.s
echo Assembling nextpas.core.simd.mask
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.mask.o   /tmp/cleanroom/nextpas.core.simd.mask.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.mask; fi
rm /tmp/cleanroom/nextpas.core.simd.mask.s
echo Assembling nextpas.core.simd.vec16
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.vec16.o   /tmp/cleanroom/nextpas.core.simd.vec16.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.vec16; fi
rm /tmp/cleanroom/nextpas.core.simd.vec16.s
echo Assembling nextpas.core.contracts
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.contracts.o   /tmp/cleanroom/nextpas.core.contracts.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.contracts; fi
rm /tmp/cleanroom/nextpas.core.contracts.s
echo Assembling nextpas.core.simd.mathutil
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.mathutil.o   /tmp/cleanroom/nextpas.core.simd.mathutil.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.mathutil; fi
rm /tmp/cleanroom/nextpas.core.simd.mathutil.s
echo Assembling nextpas.core.simd.utils
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.utils.o   /tmp/cleanroom/nextpas.core.simd.utils.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.utils; fi
rm /tmp/cleanroom/nextpas.core.simd.utils.s
echo Assembling nextpas.core.simd.cpuinfo.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.cpuinfo.base.o   /tmp/cleanroom/nextpas.core.simd.cpuinfo.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.cpuinfo.base; fi
rm /tmp/cleanroom/nextpas.core.simd.cpuinfo.base.s
echo Assembling nextpas.core.platform.posix.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.posix.base.o   /tmp/cleanroom/nextpas.core.platform.posix.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.posix.base; fi
rm /tmp/cleanroom/nextpas.core.platform.posix.base.s
echo Assembling nextpas.core.platform.linux.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.linux.base.o   /tmp/cleanroom/nextpas.core.platform.linux.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.linux.base; fi
rm /tmp/cleanroom/nextpas.core.platform.linux.base.s
echo Assembling nextpas.core.simd.cpuinfo.unix
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.cpuinfo.unix.o   /tmp/cleanroom/nextpas.core.simd.cpuinfo.unix.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.cpuinfo.unix; fi
rm /tmp/cleanroom/nextpas.core.simd.cpuinfo.unix.s
echo Assembling nextpas.core.errors
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.errors.o   /tmp/cleanroom/nextpas.core.errors.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.errors; fi
rm /tmp/cleanroom/nextpas.core.errors.s
echo Assembling nextpas.core.atomic.core
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.atomic.core.o   /tmp/cleanroom/nextpas.core.atomic.core.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.atomic.core; fi
rm /tmp/cleanroom/nextpas.core.atomic.core.s
echo Assembling nextpas.core.platform.sync.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.sync.base.o   /tmp/cleanroom/nextpas.core.platform.sync.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.sync.base; fi
rm /tmp/cleanroom/nextpas.core.platform.sync.base.s
echo Assembling nextpas.core.platform.posix.errno
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.posix.errno.o   /tmp/cleanroom/nextpas.core.platform.posix.errno.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.posix.errno; fi
rm /tmp/cleanroom/nextpas.core.platform.posix.errno.s
echo Assembling nextpas.core.platform.error
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.error.o   /tmp/cleanroom/nextpas.core.platform.error.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.error; fi
rm /tmp/cleanroom/nextpas.core.platform.error.s
echo Assembling nextpas.core.platform.posix.math
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.posix.math.o   /tmp/cleanroom/nextpas.core.platform.posix.math.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.posix.math; fi
rm /tmp/cleanroom/nextpas.core.platform.posix.math.s
echo Assembling nextpas.core.platform.sync.host
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.sync.host.o   /tmp/cleanroom/nextpas.core.platform.sync.host.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.sync.host; fi
rm /tmp/cleanroom/nextpas.core.platform.sync.host.s
echo Assembling nextpas.core.platform.sync.composite
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.sync.composite.o   /tmp/cleanroom/nextpas.core.platform.sync.composite.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.sync.composite; fi
rm /tmp/cleanroom/nextpas.core.platform.sync.composite.s
echo Assembling nextpas.core.platform.sync.mutex
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.sync.mutex.o   /tmp/cleanroom/nextpas.core.platform.sync.mutex.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.sync.mutex; fi
rm /tmp/cleanroom/nextpas.core.platform.sync.mutex.s
echo Assembling nextpas.core.platform.sync.futex
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.sync.futex.o   /tmp/cleanroom/nextpas.core.platform.sync.futex.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.sync.futex; fi
rm /tmp/cleanroom/nextpas.core.platform.sync.futex.s
echo Assembling nextpas.core.platform.sync
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.sync.o   /tmp/cleanroom/nextpas.core.platform.sync.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.sync; fi
rm /tmp/cleanroom/nextpas.core.platform.sync.s
echo Assembling nextpas.core.atomic.types
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.atomic.types.o   /tmp/cleanroom/nextpas.core.atomic.types.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.atomic.types; fi
rm /tmp/cleanroom/nextpas.core.atomic.types.s
echo Assembling nextpas.core.atomic
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.atomic.o   /tmp/cleanroom/nextpas.core.atomic.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.atomic; fi
rm /tmp/cleanroom/nextpas.core.atomic.s
echo Assembling nextpas.core.simd.cpuinfo.x86.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.cpuinfo.x86.base.o   /tmp/cleanroom/nextpas.core.simd.cpuinfo.x86.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.cpuinfo.x86.base; fi
rm /tmp/cleanroom/nextpas.core.simd.cpuinfo.x86.base.s
echo Assembling nextpas.core.simd.cpuinfo.x86.x86_64
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.cpuinfo.x86.x86_64.o   /tmp/cleanroom/nextpas.core.simd.cpuinfo.x86.x86_64.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.cpuinfo.x86.x86_64; fi
rm /tmp/cleanroom/nextpas.core.simd.cpuinfo.x86.x86_64.s
echo Assembling nextpas.core.simd.cpuinfo.x86
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.cpuinfo.x86.o   /tmp/cleanroom/nextpas.core.simd.cpuinfo.x86.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.cpuinfo.x86; fi
rm /tmp/cleanroom/nextpas.core.simd.cpuinfo.x86.s
echo Assembling nextpas.core.platform.files.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.files.base.o   /tmp/cleanroom/nextpas.core.platform.files.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.files.base; fi
rm /tmp/cleanroom/nextpas.core.platform.files.base.s
echo Assembling nextpas.core.platform.posix.helpers
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.posix.helpers.o   /tmp/cleanroom/nextpas.core.platform.posix.helpers.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.posix.helpers; fi
rm /tmp/cleanroom/nextpas.core.platform.posix.helpers.s
echo Assembling nextpas.core.platform.files.stat
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.files.stat.o   /tmp/cleanroom/nextpas.core.platform.files.stat.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.files.stat; fi
rm /tmp/cleanroom/nextpas.core.platform.files.stat.s
echo Assembling nextpas.core.platform.files.meta
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.files.meta.o   /tmp/cleanroom/nextpas.core.platform.files.meta.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.files.meta; fi
rm /tmp/cleanroom/nextpas.core.platform.files.meta.s
echo Assembling nextpas.core.platform.files.dir
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.files.dir.o   /tmp/cleanroom/nextpas.core.platform.files.dir.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.files.dir; fi
rm /tmp/cleanroom/nextpas.core.platform.files.dir.s
echo Assembling nextpas.core.platform.files.handle
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.files.handle.o   /tmp/cleanroom/nextpas.core.platform.files.handle.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.files.handle; fi
rm /tmp/cleanroom/nextpas.core.platform.files.handle.s
echo Assembling nextpas.core.platform.files
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.files.o   /tmp/cleanroom/nextpas.core.platform.files.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.files; fi
rm /tmp/cleanroom/nextpas.core.platform.files.s
echo Assembling nextpas.core.simd.scalar
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.scalar.o   /tmp/cleanroom/nextpas.core.simd.scalar.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.scalar; fi
rm /tmp/cleanroom/nextpas.core.simd.scalar.s
echo Assembling nextpas.core.simd.dispatch
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.dispatch.o   /tmp/cleanroom/nextpas.core.simd.dispatch.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.dispatch; fi
rm /tmp/cleanroom/nextpas.core.simd.dispatch.s
echo Assembling nextpas.core.simd.avx2
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.avx2.o   /tmp/cleanroom/nextpas.core.simd.avx2.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.avx2; fi
rm /tmp/cleanroom/nextpas.core.simd.avx2.s
echo Assembling nextpas.core.simd.cpuinfo
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.cpuinfo.o   /tmp/cleanroom/nextpas.core.simd.cpuinfo.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.cpuinfo; fi
rm /tmp/cleanroom/nextpas.core.simd.cpuinfo.s
echo Assembling nextpas.core.simd.intrinsics.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.intrinsics.base.o   /tmp/cleanroom/nextpas.core.simd.intrinsics.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.intrinsics.base; fi
rm /tmp/cleanroom/nextpas.core.simd.intrinsics.base.s
echo Assembling nextpas.core.simd.intrinsics.sse2
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.intrinsics.sse2.o   /tmp/cleanroom/nextpas.core.simd.intrinsics.sse2.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.intrinsics.sse2; fi
rm /tmp/cleanroom/nextpas.core.simd.intrinsics.sse2.s
echo Assembling nextpas.core.simd.ssse3
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.ssse3.o   /tmp/cleanroom/nextpas.core.simd.ssse3.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.ssse3; fi
rm /tmp/cleanroom/nextpas.core.simd.ssse3.s
echo Assembling nextpas.core.simd.sse2
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.sse2.o   /tmp/cleanroom/nextpas.core.simd.sse2.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.sse2; fi
rm /tmp/cleanroom/nextpas.core.simd.sse2.s
echo Assembling nextpas.core.simd.runtime
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.runtime.o   /tmp/cleanroom/nextpas.core.simd.runtime.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.runtime; fi
rm /tmp/cleanroom/nextpas.core.simd.runtime.s
echo Assembling nextpas.core.simd.bitops
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.bitops.o   /tmp/cleanroom/nextpas.core.simd.bitops.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.bitops; fi
rm /tmp/cleanroom/nextpas.core.simd.bitops.s
echo Assembling nextpas.core.mem.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.base.o   /tmp/cleanroom/nextpas.core.mem.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.base; fi
rm /tmp/cleanroom/nextpas.core.mem.base.s
echo Assembling nextpas.core.mem.intf
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.intf.o   /tmp/cleanroom/nextpas.core.mem.intf.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.intf; fi
rm /tmp/cleanroom/nextpas.core.mem.intf.s
echo Assembling nextpas.core.system.heap
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.system.heap.o   /tmp/cleanroom/nextpas.core.system.heap.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.system.heap; fi
rm /tmp/cleanroom/nextpas.core.system.heap.s
echo Assembling nextpas.core.mem.allocator.rtl
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.rtl.o   /tmp/cleanroom/nextpas.core.mem.allocator.rtl.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.rtl; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.rtl.s
echo Assembling nextpas.core.mem.shuffle
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.shuffle.o   /tmp/cleanroom/nextpas.core.mem.shuffle.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.shuffle; fi
rm /tmp/cleanroom/nextpas.core.mem.shuffle.s
echo Assembling nextpas.core.mem.sizeclass
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.sizeclass.o   /tmp/cleanroom/nextpas.core.mem.sizeclass.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.sizeclass; fi
rm /tmp/cleanroom/nextpas.core.mem.sizeclass.s
echo Assembling nextpas.core.mem.cache.thread
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.cache.thread.o   /tmp/cleanroom/nextpas.core.mem.cache.thread.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.cache.thread; fi
rm /tmp/cleanroom/nextpas.core.mem.cache.thread.s
echo Assembling nextpas.core.platform.thread.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.thread.base.o   /tmp/cleanroom/nextpas.core.platform.thread.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.thread.base; fi
rm /tmp/cleanroom/nextpas.core.platform.thread.base.s
echo Assembling nextpas.core.platform.thread.host
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.thread.host.o   /tmp/cleanroom/nextpas.core.platform.thread.host.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.thread.host; fi
rm /tmp/cleanroom/nextpas.core.platform.thread.host.s
echo Assembling nextpas.core.platform.thread
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.thread.o   /tmp/cleanroom/nextpas.core.platform.thread.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.thread; fi
rm /tmp/cleanroom/nextpas.core.platform.thread.s
echo Assembling nextpas.core.platform.memory
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.memory.o   /tmp/cleanroom/nextpas.core.platform.memory.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.memory; fi
rm /tmp/cleanroom/nextpas.core.platform.memory.s
echo Assembling nextpas.core.mem.span
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.span.o   /tmp/cleanroom/nextpas.core.mem.span.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.span; fi
rm /tmp/cleanroom/nextpas.core.mem.span.s
echo Assembling nextpas.core.mem.central
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.central.o   /tmp/cleanroom/nextpas.core.mem.central.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.central; fi
rm /tmp/cleanroom/nextpas.core.mem.central.s
echo Assembling nextpas.core.simd.vec
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.vec.o   /tmp/cleanroom/nextpas.core.simd.vec.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.vec; fi
rm /tmp/cleanroom/nextpas.core.simd.vec.s
echo Assembling nextpas.core.mem.allocator.growing_ia
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.growing_ia.o   /tmp/cleanroom/nextpas.core.mem.allocator.growing_ia.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.growing_ia; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.growing_ia.s
echo Assembling nextpas.core.mem.error
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.error.o   /tmp/cleanroom/nextpas.core.mem.error.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.error; fi
rm /tmp/cleanroom/nextpas.core.mem.error.s
echo Assembling nextpas.core.mem.allocator.growing
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.growing.o   /tmp/cleanroom/nextpas.core.mem.allocator.growing.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.growing; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.growing.s
echo Assembling nextpas.core.mem.allocator.callback
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.callback.o   /tmp/cleanroom/nextpas.core.mem.allocator.callback.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.callback; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.callback.s
echo Assembling nextpas.core.mem.allocator.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.base.o   /tmp/cleanroom/nextpas.core.mem.allocator.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.base; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.base.s
echo Assembling nextpas.core.mem.allocator.foundation
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.foundation.o   /tmp/cleanroom/nextpas.core.mem.allocator.foundation.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.foundation; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.foundation.s
echo Assembling nextpas.core.mem.allocator.crt
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.crt.o   /tmp/cleanroom/nextpas.core.mem.allocator.crt.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.crt; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.crt.s
echo Assembling nextpas.core.mem.allocator.guard
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.guard.o   /tmp/cleanroom/nextpas.core.mem.allocator.guard.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.guard; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.guard.s
echo Assembling nextpas.core.mem.allocator.sentinel
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.sentinel.o   /tmp/cleanroom/nextpas.core.mem.allocator.sentinel.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.sentinel; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.sentinel.s
echo Assembling nextpas.core.mem.mutex
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.mutex.o   /tmp/cleanroom/nextpas.core.mem.mutex.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.mutex; fi
rm /tmp/cleanroom/nextpas.core.mem.mutex.s
echo Assembling nextpas.core.mem.utils
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.utils.o   /tmp/cleanroom/nextpas.core.mem.utils.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.utils; fi
rm /tmp/cleanroom/nextpas.core.mem.utils.s
echo Assembling nextpas.core.mem.stats
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.stats.o   /tmp/cleanroom/nextpas.core.mem.stats.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.stats; fi
rm /tmp/cleanroom/nextpas.core.mem.stats.s
echo Assembling nextpas.core.mem.pool.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.pool.base.o   /tmp/cleanroom/nextpas.core.mem.pool.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.pool.base; fi
rm /tmp/cleanroom/nextpas.core.mem.pool.base.s
echo Assembling nextpas.core.mem.pool.fixed_slab.nginx
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.pool.fixed_slab.nginx.o   /tmp/cleanroom/nextpas.core.mem.pool.fixed_slab.nginx.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.pool.fixed_slab.nginx; fi
rm /tmp/cleanroom/nextpas.core.mem.pool.fixed_slab.nginx.s
echo Assembling nextpas.core.platform.dl
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.dl.o   /tmp/cleanroom/nextpas.core.platform.dl.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.dl; fi
rm /tmp/cleanroom/nextpas.core.platform.dl.s
echo Assembling nextpas.core.platform.path
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.path.o   /tmp/cleanroom/nextpas.core.platform.path.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.path; fi
rm /tmp/cleanroom/nextpas.core.platform.path.s
echo Assembling nextpas.core.platform.env
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.env.o   /tmp/cleanroom/nextpas.core.platform.env.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.env; fi
rm /tmp/cleanroom/nextpas.core.platform.env.s
echo Assembling nextpas.core.mem.allocator.mimalloc.loader
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.mimalloc.loader.o   /tmp/cleanroom/nextpas.core.mem.allocator.mimalloc.loader.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.mimalloc.loader; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.mimalloc.loader.s
echo Assembling nextpas.core.base.utils
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.base.utils.o   /tmp/cleanroom/nextpas.core.base.utils.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.base.utils; fi
rm /tmp/cleanroom/nextpas.core.base.utils.s
echo Assembling nextpas.core.mem.allocator.mimalloc
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.mimalloc.o   /tmp/cleanroom/nextpas.core.mem.allocator.mimalloc.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.mimalloc; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.mimalloc.s
echo Assembling nextpas.core.platform.random
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.random.o   /tmp/cleanroom/nextpas.core.platform.random.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.random; fi
rm /tmp/cleanroom/nextpas.core.platform.random.s
echo Assembling nextpas.core.platform.mmap
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.platform.mmap.o   /tmp/cleanroom/nextpas.core.platform.mmap.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.platform.mmap; fi
rm /tmp/cleanroom/nextpas.core.platform.mmap.s
echo Assembling nextpas.core.mem.memory_map
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.memory_map.o   /tmp/cleanroom/nextpas.core.mem.memory_map.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.memory_map; fi
rm /tmp/cleanroom/nextpas.core.mem.memory_map.s
echo Assembling nextpas.core.mem.allocator.mmap
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.mmap.o   /tmp/cleanroom/nextpas.core.mem.allocator.mmap.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.mmap; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.mmap.s
echo Assembling nextpas.core.mem.allocator
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.o   /tmp/cleanroom/nextpas.core.mem.allocator.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.s
echo Assembling nextpas.core.mem.secure
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.secure.o   /tmp/cleanroom/nextpas.core.mem.secure.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.secure; fi
rm /tmp/cleanroom/nextpas.core.mem.secure.s
echo Assembling nextpas.core.mem.mapped_slab_pool
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.mapped_slab_pool.o   /tmp/cleanroom/nextpas.core.mem.mapped_slab_pool.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.mapped_slab_pool; fi
rm /tmp/cleanroom/nextpas.core.mem.mapped_slab_pool.s
echo Assembling nextpas.core.mem.pool.sizeclass
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.pool.sizeclass.o   /tmp/cleanroom/nextpas.core.mem.pool.sizeclass.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.pool.sizeclass; fi
rm /tmp/cleanroom/nextpas.core.mem.pool.sizeclass.s
echo Assembling nextpas.core.mem.arena.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.arena.base.o   /tmp/cleanroom/nextpas.core.mem.arena.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.arena.base; fi
rm /tmp/cleanroom/nextpas.core.mem.arena.base.s
echo Assembling nextpas.core.mem.arena.intf
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.arena.intf.o   /tmp/cleanroom/nextpas.core.mem.arena.intf.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.arena.intf; fi
rm /tmp/cleanroom/nextpas.core.mem.arena.intf.s
echo Assembling nextpas.core.mem.allocator.fallback
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.fallback.o   /tmp/cleanroom/nextpas.core.mem.allocator.fallback.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.fallback; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.fallback.s
echo Assembling nextpas.core.text.char
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.text.char.o   /tmp/cleanroom/nextpas.core.text.char.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.text.char; fi
rm /tmp/cleanroom/nextpas.core.text.char.s
echo Assembling nextpas.core.mem.allocator.leak_check
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.leak_check.o   /tmp/cleanroom/nextpas.core.mem.allocator.leak_check.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.leak_check; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.leak_check.s
echo Assembling nextpas.core.mem.allocator.tracking
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.tracking.o   /tmp/cleanroom/nextpas.core.mem.allocator.tracking.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.tracking; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.tracking.s
echo Assembling nextpas.core.mem.allocator.stats
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.stats.o   /tmp/cleanroom/nextpas.core.mem.allocator.stats.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.stats; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.stats.s
echo Assembling nextpas.core.mem.allocator.fail
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.fail.o   /tmp/cleanroom/nextpas.core.mem.allocator.fail.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.fail; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.fail.s
echo Assembling nextpas.core.mem.arena.virtual
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.arena.virtual.o   /tmp/cleanroom/nextpas.core.mem.arena.virtual.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.arena.virtual; fi
rm /tmp/cleanroom/nextpas.core.mem.arena.virtual.s
echo Assembling nextpas.core.mem.stack_guard
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.stack_guard.o   /tmp/cleanroom/nextpas.core.mem.stack_guard.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.stack_guard; fi
rm /tmp/cleanroom/nextpas.core.mem.stack_guard.s
echo Assembling nextpas.core.mem.allocator.arena
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.allocator.arena.o   /tmp/cleanroom/nextpas.core.mem.allocator.arena.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.allocator.arena; fi
rm /tmp/cleanroom/nextpas.core.mem.allocator.arena.s
echo Assembling nextpas.core.mem.arena.concurrent
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.arena.concurrent.o   /tmp/cleanroom/nextpas.core.mem.arena.concurrent.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.arena.concurrent; fi
rm /tmp/cleanroom/nextpas.core.mem.arena.concurrent.s
echo Assembling nextpas.core.mem.arena.thread
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.arena.thread.o   /tmp/cleanroom/nextpas.core.mem.arena.thread.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.arena.thread; fi
rm /tmp/cleanroom/nextpas.core.mem.arena.thread.s
echo Assembling nextpas.core.mem.rwlock
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.rwlock.o   /tmp/cleanroom/nextpas.core.mem.rwlock.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.rwlock; fi
rm /tmp/cleanroom/nextpas.core.mem.rwlock.s
echo Assembling nextpas.core.mem.debug_wrap
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.debug_wrap.o   /tmp/cleanroom/nextpas.core.mem.debug_wrap.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.debug_wrap; fi
rm /tmp/cleanroom/nextpas.core.mem.debug_wrap.s
echo Assembling nextpas.core.mem.default
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.default.o   /tmp/cleanroom/nextpas.core.mem.default.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.default; fi
rm /tmp/cleanroom/nextpas.core.mem.default.s
echo Assembling nextpas.core.mem.pool.allocator
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.pool.allocator.o   /tmp/cleanroom/nextpas.core.mem.pool.allocator.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.pool.allocator; fi
rm /tmp/cleanroom/nextpas.core.mem.pool.allocator.s
echo Assembling nextpas.core.mem.pool
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.pool.o   /tmp/cleanroom/nextpas.core.mem.pool.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.pool; fi
rm /tmp/cleanroom/nextpas.core.mem.pool.s
echo Assembling nextpas.core.mem.pool.fixed_slab
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.pool.fixed_slab.o   /tmp/cleanroom/nextpas.core.mem.pool.fixed_slab.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.pool.fixed_slab; fi
rm /tmp/cleanroom/nextpas.core.mem.pool.fixed_slab.s
echo Assembling nextpas.core.mem
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.o   /tmp/cleanroom/nextpas.core.mem.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem; fi
rm /tmp/cleanroom/nextpas.core.mem.s
echo Assembling nextpas.core.mem.ring_buffer
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.ring_buffer.o   /tmp/cleanroom/nextpas.core.mem.ring_buffer.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.ring_buffer; fi
rm /tmp/cleanroom/nextpas.core.mem.ring_buffer.s
echo Assembling nextpas.core.mem.blockpool
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.blockpool.o   /tmp/cleanroom/nextpas.core.mem.blockpool.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.blockpool; fi
rm /tmp/cleanroom/nextpas.core.mem.blockpool.s
echo Assembling nextpas.core.mem.pool.slab
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.pool.slab.o   /tmp/cleanroom/nextpas.core.mem.pool.slab.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.pool.slab; fi
rm /tmp/cleanroom/nextpas.core.mem.pool.slab.s
echo Assembling nextpas.core.mem.pool.fixed
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.pool.fixed.o   /tmp/cleanroom/nextpas.core.mem.pool.fixed.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.pool.fixed; fi
rm /tmp/cleanroom/nextpas.core.mem.pool.fixed.s
echo Assembling nextpas.core.mem.arena.local
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.arena.local.o   /tmp/cleanroom/nextpas.core.mem.arena.local.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.arena.local; fi
rm /tmp/cleanroom/nextpas.core.mem.arena.local.s
echo Assembling nextpas.core.mem.arena.chunked
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.arena.chunked.o   /tmp/cleanroom/nextpas.core.mem.arena.chunked.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.arena.chunked; fi
rm /tmp/cleanroom/nextpas.core.mem.arena.chunked.s
echo Assembling nextpas.core.simd.memutils
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.memutils.o   /tmp/cleanroom/nextpas.core.simd.memutils.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.memutils; fi
rm /tmp/cleanroom/nextpas.core.simd.memutils.s
echo Assembling nextpas.core.simd.dataplane
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.dataplane.o   /tmp/cleanroom/nextpas.core.simd.dataplane.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd.dataplane; fi
rm /tmp/cleanroom/nextpas.core.simd.dataplane.s
echo Assembling nextpas.core.simd
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.simd.o   /tmp/cleanroom/nextpas.core.simd.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.simd; fi
rm /tmp/cleanroom/nextpas.core.simd.s
echo Assembling nextpas.core.mem.dynarray
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.mem.dynarray.o   /tmp/cleanroom/nextpas.core.mem.dynarray.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.mem.dynarray; fi
rm /tmp/cleanroom/nextpas.core.mem.dynarray.s
echo Assembling nextpas.core.bytes.ops.capacity
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.ops.capacity.o   /tmp/cleanroom/nextpas.core.bytes.ops.capacity.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.ops.capacity; fi
rm /tmp/cleanroom/nextpas.core.bytes.ops.capacity.s
echo Assembling nextpas.core.bytes.ops.ring
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.ops.ring.o   /tmp/cleanroom/nextpas.core.bytes.ops.ring.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.ops.ring; fi
rm /tmp/cleanroom/nextpas.core.bytes.ops.ring.s
echo Assembling nextpas.core.bytes.ops.snapshot
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.ops.snapshot.o   /tmp/cleanroom/nextpas.core.bytes.ops.snapshot.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.ops.snapshot; fi
rm /tmp/cleanroom/nextpas.core.bytes.ops.snapshot.s
echo Assembling nextpas.core.bytes.ops.hash
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.ops.hash.o   /tmp/cleanroom/nextpas.core.bytes.ops.hash.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.ops.hash; fi
rm /tmp/cleanroom/nextpas.core.bytes.ops.hash.s
echo Assembling nextpas.core.text.unicode.types
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.text.unicode.types.o   /tmp/cleanroom/nextpas.core.text.unicode.types.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.text.unicode.types; fi
rm /tmp/cleanroom/nextpas.core.text.unicode.types.s
echo Assembling nextpas.core.text.unicode.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.text.unicode.base.o   /tmp/cleanroom/nextpas.core.text.unicode.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.text.unicode.base; fi
rm /tmp/cleanroom/nextpas.core.text.unicode.base.s
echo Assembling nextpas.core.text.unicode.utils
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.text.unicode.utils.o   /tmp/cleanroom/nextpas.core.text.unicode.utils.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.text.unicode.utils; fi
rm /tmp/cleanroom/nextpas.core.text.unicode.utils.s
echo Assembling nextpas.core.text.utf8
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.text.utf8.o   /tmp/cleanroom/nextpas.core.text.utf8.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.text.utf8; fi
rm /tmp/cleanroom/nextpas.core.text.utf8.s
echo Assembling nextpas.core.bytes.binary
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.binary.o   /tmp/cleanroom/nextpas.core.bytes.binary.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.binary; fi
rm /tmp/cleanroom/nextpas.core.bytes.binary.s
echo Assembling nextpas.core.bytes.ops.text
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.ops.text.o   /tmp/cleanroom/nextpas.core.bytes.ops.text.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.ops.text; fi
rm /tmp/cleanroom/nextpas.core.bytes.ops.text.s
echo Assembling nextpas.core.text.unicode.props
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.text.unicode.props.o   /tmp/cleanroom/nextpas.core.text.unicode.props.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.text.unicode.props; fi
rm /tmp/cleanroom/nextpas.core.text.unicode.props.s
echo Assembling nextpas.core.bytes.ops.ascii
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.ops.ascii.o   /tmp/cleanroom/nextpas.core.bytes.ops.ascii.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.ops.ascii; fi
rm /tmp/cleanroom/nextpas.core.bytes.ops.ascii.s
echo Assembling nextpas.core.bytes.textbatch
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.textbatch.o   /tmp/cleanroom/nextpas.core.bytes.textbatch.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.textbatch; fi
rm /tmp/cleanroom/nextpas.core.bytes.textbatch.s
echo Assembling nextpas.core.base
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.base.o   /tmp/cleanroom/nextpas.core.base.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.base; fi
rm /tmp/cleanroom/nextpas.core.base.s
echo Assembling nextpas.core.bytes.ops.search
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.ops.search.o   /tmp/cleanroom/nextpas.core.bytes.ops.search.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.ops.search; fi
rm /tmp/cleanroom/nextpas.core.bytes.ops.search.s
echo Assembling nextpas.core.bytes.ops
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.ops.o   /tmp/cleanroom/nextpas.core.bytes.ops.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.ops; fi
rm /tmp/cleanroom/nextpas.core.bytes.ops.s
echo Assembling nextpas.core.bytes.ops.vec
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.ops.vec.o   /tmp/cleanroom/nextpas.core.bytes.ops.vec.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.ops.vec; fi
rm /tmp/cleanroom/nextpas.core.bytes.ops.vec.s
echo Assembling nextpas.core.bytes.ops.append
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.ops.append.o   /tmp/cleanroom/nextpas.core.bytes.ops.append.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.ops.append; fi
rm /tmp/cleanroom/nextpas.core.bytes.ops.append.s
echo Assembling nextpas.core.bytes.builder.value
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.builder.value.o   /tmp/cleanroom/nextpas.core.bytes.builder.value.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.builder.value; fi
rm /tmp/cleanroom/nextpas.core.bytes.builder.value.s
echo Assembling nextpas.core.bytes.shared
/usr/bin/as --64 -o /tmp/cleanroom/nextpas.core.bytes.shared.o   /tmp/cleanroom/nextpas.core.bytes.shared.s
if [ $? != 0 ]; then DoExitAsm nextpas.core.bytes.shared; fi
rm /tmp/cleanroom/nextpas.core.bytes.shared.s

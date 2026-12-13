import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';

typedef _GetDiskFreeSpaceExNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint16>,
  ffi.Pointer<ffi.Uint64>,
  ffi.Pointer<ffi.Uint64>,
  ffi.Pointer<ffi.Uint64>,
);
typedef _GetDiskFreeSpaceExDart = int Function(
  ffi.Pointer<ffi.Uint16>,
  ffi.Pointer<ffi.Uint64>,
  ffi.Pointer<ffi.Uint64>,
  ffi.Pointer<ffi.Uint64>,
);

final _getDiskFreeSpaceEx = ffi.DynamicLibrary.open('kernel32.dll')
    .lookupFunction<_GetDiskFreeSpaceExNative, _GetDiskFreeSpaceExDart>(
      'GetDiskFreeSpaceExW',
    );

int? windowsAvailableDiskBytes(String path) {
  final nativePath = path.toNativeUtf16();
  final available = calloc<ffi.Uint64>();
  try {
    final success = _getDiskFreeSpaceEx(
      nativePath.cast<ffi.Uint16>(),
      available,
      ffi.nullptr.cast<ffi.Uint64>(),
      ffi.nullptr.cast<ffi.Uint64>(),
    );
    return success == 0 ? null : available.value;
  } finally {
    calloc.free(available);
    calloc.free(nativePath);
  }
}

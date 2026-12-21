## Decode the first oriented frame into Pixie's premultiplied RGBA layout.
import std/os
from pkg/pixie import Image, newImage

{.passL: "-framework CoreFoundation -framework CoreGraphics -framework ImageIO".}
const ImageHeader = currentSourcePath().parentDir / "imageio.h"
type
  CGImage {.importc: "struct CGImage", header: ImageHeader, incompleteStruct.} = object
  CGImageRef = ptr CGImage

{.push importc, cdecl, header: ImageHeader.}
proc merendaCreateImage(bytes: ptr uint8, length: csize_t, maxPixels: int64): CGImageRef
proc merendaDrawImage(image: CGImageRef, pixels: pointer): bool
proc CGImageGetWidth(image: CGImageRef): csize_t
proc CGImageGetHeight(image: CGImageRef): csize_t
proc CGImageRelease(image: CGImageRef)
{.pop.}

proc decodeNativeImage*(bytes: string, maxPixels: int): Image =
  if bytes.len == 0:
    return
  let image =
    merendaCreateImage(cast[ptr uint8](bytes.cstring), bytes.len.csize_t, maxPixels)
  if image.isNil:
    return
  defer:
    CGImageRelease(image)
  let
    width = CGImageGetWidth(image).int
    height = CGImageGetHeight(image).int
  if width > 0 and height > 0 and width <= maxPixels div height:
    result = newImage(width, height)
    if not merendaDrawImage(image, addr result.data[0]):
      result = nil

## Decode local raster files on a worker. SVG uses Kosmo's editable diagram view.
import std/[os, strutils]
from pkg/pixie import Image, decodeImage, decodeImageDimensions
import ./filesystem/filekinds
when defined(macosx):
  import ./private/macosimages

const
  MaxImageBytes = 128 * 1024 * 1024
  MaxImagePixels = 64 * 1024 * 1024

type DecodedImage* = object
  pixels*: Image
  fileSize*: int64
  error*: string

func nativeFormat(ext: string): bool =
  when defined(macosx):
    ext in [".avif", ".heic", ".heif", ".ico", ".tif", ".tiff", ".webp"]

func isRasterImagePath*(path: string): bool =
  let ext = path.splitFile.ext.toLowerAscii()
  ext.nativeFormat() or
    ext in [".png", ".jpg", ".jpeg", ".jpe", ".jfif", ".gif", ".bmp", ".ppm", ".qoi"]

proc readRasterImage*(path: string): DecodedImage =
  try:
    if not path.isRegularFile():
      result.error = "Image file is unavailable."
      return
    let file = open(path, fmRead)
    defer:
      file.close()
    result.fileSize = file.getFileSize()
    if result.fileSize <= 0 or result.fileSize > MaxImageBytes:
      result.error = (
        if result.fileSize <= 0: "Image file is empty."
        else: "Image file exceeds 128 MiB."
      )
      return
    var bytes = newString(result.fileSize.int)
    if file.readBuffer(addr bytes[0], bytes.len) != bytes.len:
      result.error = "Image changed while reading. Reload to try again."
      return
    when defined(macosx):
      let ext = path.splitFile.ext.toLowerAscii()
      if ext.nativeFormat() or ext in [".gif", ".jpeg", ".jpg", ".jpe", ".jfif"]:
        result.pixels = decodeNativeImage(bytes, MaxImagePixels)
        if result.pixels.isNil:
          result.error = "Unable to decode image or image exceeds 64 megapixels."
        return
    let size = decodeImageDimensions(bytes)
    if size.width <= 0 or size.height <= 0 or size.width > MaxImagePixels div size.height:
      result.error = "Invalid image size or image exceeds 64 megapixels."
      return
    result.pixels = decodeImage(bytes)
  except CatchableError as err:
    result.error = "Could not load image. " & err.msg

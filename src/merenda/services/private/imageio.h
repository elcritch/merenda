#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>

// The backing bytes remain owned by the caller through CGImageRelease.
static inline CGImageRef merendaCreateImage(const unsigned char *bytes,
                                           size_t length, int64_t maxPixels) {
  CFDataRef data = CFDataCreateWithBytesNoCopy(NULL, bytes, length, kCFAllocatorNull);
  if (!data) return NULL;
  CGImageSourceRef source = CGImageSourceCreateWithData(data, NULL);
  CFRelease(data);
  if (!source) return NULL;

  // Check dimensions before asking Image I/O for a full-resolution frame.
  CFDictionaryRef properties = CGImageSourceCopyPropertiesAtIndex(source, 0, NULL);
  int64_t width = 0, height = 0;
  if (properties) {
    CFNumberRef w = CFDictionaryGetValue(properties, kCGImagePropertyPixelWidth);
    CFNumberRef h = CFDictionaryGetValue(properties, kCGImagePropertyPixelHeight);
    if (w) CFNumberGetValue(w, kCFNumberSInt64Type, &width);
    if (h) CFNumberGetValue(h, kCFNumberSInt64Type, &height);
    CFRelease(properties);
  }

  CGImageRef image = NULL;
  if (width > 0 && height > 0 && width <= maxPixels / height) {
    // Without a thumbnail size limit the transform applies EXIF orientation
    // to the full-size image, even if the file has an embedded thumbnail.
    const void *keys[] = {kCGImageSourceCreateThumbnailFromImageAlways,
                          kCGImageSourceCreateThumbnailWithTransform};
    const void *values[] = {kCFBooleanTrue, kCFBooleanTrue};
    CFDictionaryRef options = CFDictionaryCreate(NULL, keys, values, 2,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    image = CGImageSourceCreateThumbnailAtIndex(source, 0, options);
    CFRelease(options);
  }
  CFRelease(source);
  return image;
}

static inline bool merendaDrawImage(CGImageRef image, void *pixels) {
  size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
  CGColorSpaceRef colors = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(pixels, width, height, 8, width * 4,
      colors, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
  CGColorSpaceRelease(colors);
  if (!ctx) return false;
  CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), image);
  CGContextRelease(ctx);
  return true;
}

## Names shared by pasteboard providers and consumers.

const
  GeneralPasteboardName* = "NSGeneralPboard"
  DragPasteboardName* = "NSDragPboard"
  FindPasteboardName* = "NSFindPboard"
  FontPasteboardName* = "NSFontPboard"
  RulerPasteboardName* = "NSRulerPboard"

  PasteboardTypeString* = "public.utf8-plain-text"
  PasteboardTypeTextStorage* = "nimkit.text-storage"
  PasteboardTypeData* = "public.data"
  PasteboardTypePropertyList* = "com.apple.property-list"
  PasteboardTypeUrl* = "public.url"
  PasteboardTypeFile* = "public.file-url"
  PasteboardTypeColor* = "public.color"
  PasteboardTypeFont* = "public.font"
  PasteboardTypeImage* = "public.image"
  PasteboardTypePromisedFile* = "com.apple.pasteboard.promised-file-url"
  PasteboardTypePlainText* = PasteboardTypeString
  PasteboardTypeAttributedText* = PasteboardTypeTextStorage
  PasteboardTypeRTF* = "public.rtf"
  PasteboardTypeRTFD* = "com.apple.rtfd"
  PasteboardTypeHTML* = "public.html"
  PasteboardTypeFilePromise* = PasteboardTypePromisedFile

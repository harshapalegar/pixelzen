// The clipboard from outside Zen, for the live tests (Scripts/clipboard-test.sh, Scripts/context-test.sh):
//   osascript -l JavaScript Scripts/clipboard.js <what> <folder> [argument]
//   secret     "yes" when it holds what a password manager copied (put back, it wouldn't be cleared in time)
//   keep       every format of every item it holds, into <folder> (only the user can read it; delete it after)
//   putBack    what `keep` kept, back on the clipboard
//   touched    since `keep`: "no", "by the test" (nothing on it, the PNG file [argument 2], or one of the texts in
//              <argument>, between |, or read_clipboard's words for no text) or "by someone" (anything else: left alone)
//   image      the PNG file <argument> on it
//   text       the text <argument> on it
//   holds      "the image" (the PNG file <argument>, byte for byte) or "no image", and its text if it has any
function run(argv) {
  ObjC.import("AppKit")
  const pb = $.NSPasteboard.generalPasteboard, dir = argv[1]
  switch (argv[0]) {
    case "secret":
      return (ObjC.deepUnwrap(pb.types) || []).includes("org.nspasteboard.ConcealedType") ? "yes" : "no"
    case "keep": {
      const items = pb.pasteboardItems, kept = []
      for (let i = 0; i < items.count; i++) {
        const item = items.objectAtIndex(i), formats = item.types, entry = []
        for (let j = 0; j < formats.count; j++) {
          const type = formats.objectAtIndex(j), data = item.dataForType(type)
          if (data.isNil()) continue
          const file = dir + "/" + i + "-" + j
          data.writeToFileAtomically(file, true)
          entry.push([ObjC.unwrap(type), file])
        }
        kept.push(entry)
      }
      $(JSON.stringify(kept)).writeToFileAtomicallyEncodingError(dir + "/items.json", true, $.NSUTF8StringEncoding, null)
      $(String(pb.changeCount)).writeToFileAtomicallyEncodingError(dir + "/count", true, $.NSUTF8StringEncoding, null)
      return "kept " + kept.length
    }
    case "touched": {
      const count = $.NSString.stringWithContentsOfFileEncodingError(dir + "/count", $.NSUTF8StringEncoding, null)
      if (!count.isNil() && ObjC.unwrap(count) === String(pb.changeCount)) return "no"
      const text = pb.stringForType("public.utf8-plain-text"), image = pb.dataForType("public.png")
      const types = ObjC.deepUnwrap(pb.types) || []
      if (text.isNil()) {
        if (types.length === 0) return "by the test"
        const ours = argv[3] && !image.isNil() && image.isEqualToData($.NSData.dataWithContentsOfFile(argv[3]))
        return ours ? "by the test" : "by someone"
      }
      const words = ObjC.unwrap(text)
      const texts = (argv[2] || "").split("|").filter((t) => t.length > 0)
      const ours = words === "" || words === "The clipboard has no text." || texts.some((t) => t.includes(words))
      return ours ? "by the test" : "by someone"
    }
    case "putBack": {
      const json = $.NSString.stringWithContentsOfFileEncodingError(dir + "/items.json", $.NSUTF8StringEncoding, null)
      if (json.isNil()) return "nothing kept"
      pb.clearContents
      const objects = $.NSMutableArray.array
      for (const entry of JSON.parse(ObjC.unwrap(json))) {
        if (!entry.length) continue
        const item = $.NSPasteboardItem.alloc.init
        for (const [type, file] of entry) item.setDataForType($.NSData.dataWithContentsOfFile(file), type)
        objects.addObject(item)
      }
      if (objects.count > 0) pb.writeObjects(objects)
      return "put back " + objects.count
    }
    case "image":
      pb.clearContents
      pb.setDataForType($.NSData.dataWithContentsOfFile(argv[2]), "public.png")
      return ""
    case "text":
      pb.clearContents
      pb.setStringForType($(argv[2]), "public.utf8-plain-text")
      return ""
    case "holds": {
      const data = pb.dataForType("public.png"), text = pb.stringForType("public.utf8-plain-text")
      const image = !data.isNil() && data.isEqualToData($.NSData.dataWithContentsOfFile(argv[2]))
      return (image ? "the image" : "no image") + (text.isNil() ? "" : ' and "' + ObjC.unwrap(text) + '"')
    }
  }
  return "unknown: " + argv[0]
}

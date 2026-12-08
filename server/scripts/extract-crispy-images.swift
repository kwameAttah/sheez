// Extract embedded dish photos from "Crispy Menu.pdf".
//
// The Crispy Crust menu is a Canva-style export: every photo is an embedded
// JPEG nested inside Form XObjects. This walks the page resource tree, recurses
// into Form XObjects, and writes each non-decorative image (>= 80px on a side)
// to ./raw/. The repeated 6720x3780 wood-table background (XObject X5) and the
// 576x720 decorative element (X8) are the only ones to discard after extraction.
//
// macOS has no poppler/pdfimages; CoreGraphics ships with the OS, so this needs
// no extra tooling:
//
//   swift server/scripts/extract-crispy-images.swift "/abs/path/to/Crispy Menu.pdf"
//
// Then visually map the useful photos and copy them into
// server/scripts/assets/crispy-crust/<product-slug>.jpg.

import Quartz
import Foundation

let pdfPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "Crispy Menu.pdf"
let outDir = "raw"

guard let doc = CGPDFDocument(URL(fileURLWithPath: pdfPath) as CFURL) else {
    FileHandle.standardError.write("Could not open PDF at \(pdfPath)\n".data(using: .utf8)!)
    exit(1)
}
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func walk(_ xo: CGPDFDictionaryRef, _ pagePtr: UnsafeMutablePointer<Int>) {
    CGPDFDictionaryApplyFunction(xo, { (key, obj, info) in
        var stream: CGPDFStreamRef? = nil
        guard CGPDFObjectGetValue(obj, .stream, &stream), let st = stream else { return }
        guard let sdict = CGPDFStreamGetDictionary(st) else { return }
        var subtype: UnsafePointer<Int8>? = nil
        CGPDFDictionaryGetName(sdict, "Subtype", &subtype)
        let sub = subtype != nil ? String(cString: subtype!) : "?"
        let page = info!.assumingMemoryBound(to: Int.self).pointee
        if sub == "Image" {
            var w = 0, h = 0
            CGPDFDictionaryGetInteger(sdict, "Width", &w)
            CGPDFDictionaryGetInteger(sdict, "Height", &h)
            var fmt: CGPDFDataFormat = .raw
            guard let data = CGPDFStreamCopyData(st, &fmt) else { return }
            if fmt == .jpegEncoded, w >= 80, h >= 80 {
                let name = "\(outDir)/p\(page)_\(String(cString: key))_\(w)x\(h).jpg"
                try? (data as Data).write(to: URL(fileURLWithPath: name))
                print("saved \(name) (\((data as Data).count) bytes)")
            }
        } else if sub == "Form" {
            var fres: CGPDFDictionaryRef? = nil
            if CGPDFDictionaryGetDictionary(sdict, "Resources", &fres), let fr = fres {
                var fxo: CGPDFDictionaryRef? = nil
                if CGPDFDictionaryGetDictionary(fr, "XObject", &fxo), let fx = fxo {
                    walk(fx, info!.assumingMemoryBound(to: Int.self))
                }
            }
        }
    }, pagePtr)
}

for i in 1...doc.numberOfPages {
    guard let page = doc.page(at: i), let pdict = page.dictionary else { continue }
    var res: CGPDFDictionaryRef? = nil
    guard CGPDFDictionaryGetDictionary(pdict, "Resources", &res), let r = res else { continue }
    var xobj: CGPDFDictionaryRef? = nil
    guard CGPDFDictionaryGetDictionary(r, "XObject", &xobj), let xo = xobj else { continue }
    var pg = i
    withUnsafeMutablePointer(to: &pg) { walk(xo, $0) }
}
print("done")

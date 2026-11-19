#!/usr/bin/env swift
//
// Pixelates every occurrence of the given strings in PNG screenshots, in place.
//
//   swift scripts/redact-screenshots.swift --redact rss.example.com --redact someUser a.png b.png
//
// Vision's text recognizer finds the words; matching ignores case and spaces,
// and a match grows to the whole whitespace-delimited token around it, so
// "https://host/" goes as one piece when only "host" was asked for. Prints a
// line per redaction so a run can be checked against what's on screen.
//
import AppKit
import CoreImage
import Vision

var targets: [String] = []
var files: [String] = []
var args = CommandLine.arguments.dropFirst()
while let arg = args.popFirst() {
    if arg == "--redact", let value = args.popFirst() {
        if !value.isEmpty { targets.append(value) }
    } else {
        files.append(arg)
    }
}
guard !targets.isEmpty, !files.isEmpty else {
    FileHandle.standardError.write("usage: redact-screenshots.swift --redact STRING [--redact STRING ...] FILE...\n".data(using: .utf8)!)
    exit(2)
}

func normalized(_ s: String) -> String { s.lowercased().filter { !$0.isWhitespace } }

/// Ranges in `text` covering each target, widened to the surrounding token.
func matches(in text: String) -> [Range<String.Index>] {
    // Map positions in the space-free, lowercased text back to `text`.
    var indices: [String.Index] = []
    var flat = ""
    for i in text.indices where !text[i].isWhitespace {
        indices.append(i)
        flat.append(contentsOf: text[i].lowercased())
    }
    // lowercased() can change length for a few scripts; skip mapping if so.
    guard flat.count == indices.count else { return [] }
    let flatChars = Array(flat)
    var found: [Range<String.Index>] = []
    for target in targets.map(normalized) {
        let t = Array(target)
        guard !t.isEmpty, t.count <= flatChars.count else { continue }
        var i = 0
        while i + t.count <= flatChars.count {
            if Array(flatChars[i..<i + t.count]) == t {
                var lo = indices[i]
                var hi = text.index(after: indices[i + t.count - 1])
                while lo > text.startIndex, !text[text.index(before: lo)].isWhitespace { lo = text.index(before: lo) }
                while hi < text.endIndex, !text[hi].isWhitespace { hi = text.index(after: hi) }
                found.append(lo..<hi)
                i += t.count
            } else {
                i += 1
            }
        }
    }
    return found
}

let context = CIContext()
var failed = false

for path in files {
    let url = URL(fileURLWithPath: path)
    guard let input = CIImage(contentsOf: url) else {
        FileHandle.standardError.write("can't read \(path)\n".data(using: .utf8)!)
        failed = true
        continue
    }
    let extent = input.extent

    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    do {
        try VNImageRequestHandler(ciImage: input).perform([request])
    } catch {
        FileHandle.standardError.write("OCR failed on \(path): \(error)\n".data(using: .utf8)!)
        failed = true
        continue
    }

    var boxes: [CGRect] = []
    for observation in request.results ?? [] {
        guard let candidate = observation.topCandidates(1).first else { continue }
        for range in matches(in: candidate.string) {
            // Fall back to the whole line if Vision can't place the substring.
            let normalizedBox = (try? candidate.boundingBox(for: range))?.boundingBox ?? observation.boundingBox
            // Vision's boxes are normalized with a bottom-left origin, as CIImage's are.
            var box = VNImageRectForNormalizedRect(normalizedBox, Int(extent.width), Int(extent.height))
            // Glyph boxes hug the letters; pad so ascenders and descenders go too.
            box = box.insetBy(dx: -box.height * 0.25, dy: -box.height * 0.2).integral.intersection(extent)
            boxes.append(box)
            print("  \(url.lastPathComponent): \"\(candidate.string[range])\" at \(Int(box.minX)),\(Int(extent.height - box.maxY)) \(Int(box.width))x\(Int(box.height))")
        }
    }
    guard !boxes.isEmpty else { continue }

    var output = input
    for box in boxes {
        // Blocks about a third of the text's height: unreadable, still looks
        // like text was there. CIPixellate samples one pixel per block, which
        // turns big sparse text into a few stray black squares, so average
        // each block instead: shrink with a proper filter, grow back with
        // nearest-neighbour sampling.
        let block = max(8, (box.height / 3).rounded())
        let shrink = 1 / block
        let moved = input.cropped(to: box)
            .transformed(by: CGAffineTransform(translationX: -box.minX, y: -box.minY))
        let small = moved
            .clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: shrink,
                kCIInputAspectRatioKey: 1,
            ])
            .cropped(to: CGRect(x: 0, y: 0, width: ceil(box.width * shrink), height: ceil(box.height * shrink)))
        let pixelated = small
            .samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: block, y: block)
                .concatenating(CGAffineTransform(translationX: box.minX, y: box.minY)))
            .cropped(to: box)
        output = pixelated.composited(over: output)
    }

    guard let cg = context.createCGImage(output, from: extent),
          let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
        FileHandle.standardError.write("can't encode \(path)\n".data(using: .utf8)!)
        failed = true
        continue
    }
    do { try png.write(to: url) } catch {
        FileHandle.standardError.write("can't write \(path): \(error)\n".data(using: .utf8)!)
        failed = true
    }
}

exit(failed ? 1 : 0)

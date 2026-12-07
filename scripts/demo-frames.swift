// Pulls evenly spaced frames out of a screen recording: demo-frames.swift movie outdir leadSeconds durationSeconds fps width
import AVFoundation
import AppKit

let a = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: a[1]))
let lead = Double(a[3])!, duration = Double(a[4])!, fps = Double(a[5])!, width = Int(a[6])!
let gen = AVAssetImageGenerator(asset: asset)
gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 120)
gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 120)
gen.appliesPreferredTrackTransform = true
let height = width * 3 / 4
gen.maximumSize = CGSize(width: width, height: height)
let count = Int(duration * fps)
for i in 0..<count {
    let t = CMTime(seconds: lead + Double(i) / fps, preferredTimescale: 600)
    guard let img = try? gen.copyCGImage(at: t, actualTime: nil) else { print("no frame at \(t.seconds)"); exit(1) }
    let rep = NSBitmapImageRep(cgImage: img)
    let name = String(format: "%@/f%04d.png", a[2], i)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: name))
}
print("\(count) frames")

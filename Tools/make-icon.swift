// Draws the app icon: a ring of lamp light smouldering in the haze.
// Usage: swift Tools/make-icon.swift   (writes Resources/AppIcon.icns and docs/icon.png)
import SwiftUI
import AppKit

struct Icon: View {
    let ember = Color(red: 1.0, green: 0.55, blue: 0.18), lamp = Color(red: 1.0, green: 0.86, blue: 0.66)

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: 186, style: .continuous)
        let arc = Circle().trim(from: 0, to: 0.74).rotation(.degrees(-90))
        ZStack {
            tile.fill(LinearGradient(colors: [Color(red: 0.25, green: 0.235, blue: 0.22), Color(red: 0.085, green: 0.08, blue: 0.075)],
                                     startPoint: .top, endPoint: .bottom))
            ZStack {
                Circle().fill(RadialGradient(colors: [ember.opacity(0.38), .clear], center: .center, startRadius: 20, endRadius: 400))
                Circle().stroke(.white.opacity(0.08), lineWidth: 62).frame(width: 440, height: 440)
                arc.stroke(ember, style: StrokeStyle(lineWidth: 84, lineCap: .round)).frame(width: 440, height: 440).blur(radius: 46).opacity(0.85)
                arc.stroke(AngularGradient(colors: [ember.opacity(0.75), lamp], center: .center, startAngle: .degrees(-90), endAngle: .degrees(176)),
                           style: StrokeStyle(lineWidth: 62, lineCap: .round)).frame(width: 440, height: 440)
                // The glowing end of the ring.
                Circle().fill(ember).frame(width: 150).blur(radius: 40).offset(x: -219, y: 14)
                Circle().fill(.white).frame(width: 34).blur(radius: 5).offset(x: -219, y: 14)
            }
            .clipShape(tile)
            tile.strokeBorder(LinearGradient(colors: [.white.opacity(0.30), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 5)
        }
        .frame(width: 824, height: 824)
        .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
        .frame(width: 1024, height: 1024)
    }
}

@MainActor func png(_ pixels: Int) -> Data {
    let renderer = ImageRenderer(content: Icon())
    renderer.scale = CGFloat(pixels) / 1024
    return NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
}

try MainActor.assumeIsolated {
    let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
    try? FileManager.default.removeItem(at: set)
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for size in [16, 32, 128, 256, 512] {
        try png(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
        try png(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
    }
    try png(512).write(to: URL(fileURLWithPath: "docs/icon.png"))
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    tool.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
    try tool.run(); tool.waitUntilExit()
}

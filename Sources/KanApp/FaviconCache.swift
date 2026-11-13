import AppKit
import KanRPC

/// Favicons by host, kept in the data directory so restored and discarded
/// tabs show their site icon before the page loads.
enum FaviconCache {
  private static var directory: URL { KanRPC.supportDirectory.appendingPathComponent("Favicons", isDirectory: true) }
  private static var memory: [String: NSImage] = [:]

  static func image(for url: String) -> NSImage? {
    guard let host = host(url) else { return nil }
    if let image = memory[host] { return image }
    guard let image = NSImage(contentsOf: file(host)) else { return nil }
    image.size = NSSize(width: 16, height: 16)
    memory[host] = image
    return image
  }

  static func store(_ image: NSImage, for url: String) {
    guard let host = host(url) else { return }
    memory[host] = image
    guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { return }
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? png.write(to: file(host), options: .atomic)
  }

  private static func host(_ url: String) -> String? {
    guard let host = URL(string: url)?.host, !host.isEmpty else { return nil }
    return host
  }

  private static func file(_ host: String) -> URL {
    directory.appendingPathComponent(host.replacingOccurrences(of: "/", with: "_") + ".png")
  }
}

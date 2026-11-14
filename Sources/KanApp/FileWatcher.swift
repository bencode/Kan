import Foundation

/// Calls back when a file changes, including saves that replace it
/// (write a new file, rename it over the old one): after a rename or
/// delete it watches the path again. Changes are debounced.
final class FileWatcher {
  let path: String
  private let onChange: () -> Void
  private var source: DispatchSourceFileSystemObject?
  private var pending: DispatchWorkItem?
  private var stopped = false
  /// Retries while the path is missing (between a delete and a new file);
  /// a file gone for good is let go.
  private var retries = 0
  /// The file stayed missing and is no longer watched.
  private(set) var gaveUp = false

  init(path: String, onChange: @escaping () -> Void) {
    self.path = path
    self.onChange = onChange
    attach()
  }

  deinit { stop() }

  func stop() {
    stopped = true
    pending?.cancel()
    source?.cancel()
    source = nil
  }

  private func attach() {
    guard !stopped else { return }
    let fd = open(path, O_EVTONLY)
    guard fd >= 0 else {
      retries += 1
      guard retries <= 20 else { gaveUp = true; return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.attach() }
      return
    }
    retries = 0
    let events: DispatchSource.FileSystemEvent = [.write, .extend, .delete, .rename]
    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: events, queue: .main)
    source.setEventHandler { [weak self, weak source] in
      guard let self, let source else { return }
      if !source.data.intersection([.delete, .rename]).isEmpty {
        source.cancel()
        self.source = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.attach() }
      }
      self.changed()
    }
    source.setCancelHandler { close(fd) }
    source.resume()
    self.source = source
  }

  private func changed() {
    pending?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, !self.stopped else { return }
      self.onChange()
    }
    pending = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
  }
}

import AppKit

@main @MainActor struct BrandTests {
  static func main() async throws {
    var reduced = true
    let motion = MenuPulse(reduceMotion: { reduced })
    motion.play()
    try await Task.sleep(for: .milliseconds(50))
    precondition(motion.frame == 0)
    reduced = false
    motion.play()
    await Task.yield()
    try await Task.sleep(for: .milliseconds(50))
    precondition(motion.frame > 0)
    reduced = true
    try await Task.sleep(for: .milliseconds(120))
    precondition(motion.frame == 0)
    let active = MenuPulse(reduceMotion: { false })
    active.play()
    try await Task.sleep(for: .milliseconds(40))
    active.stop()
    precondition(active.frame == 0)
    let cycle = MenuPulse(reduceMotion: { false })
    cycle.play()
    for _ in 0..<100 {
      try await Task.sleep(for: .milliseconds(20))
      if cycle.frame == 0 { break }
    }
    precondition(cycle.frame == 0)
    cycle.play()
    try await Task.sleep(for: .milliseconds(60))
    precondition(cycle.frame == 0)
    print("Menu icon: reduced motion, cancellation, return to rest and repeat suppression passed")
  }
}

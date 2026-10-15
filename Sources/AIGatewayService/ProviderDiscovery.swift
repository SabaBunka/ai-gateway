import GatewayCore

actor ProviderDiscovery {
  private(set) var isRunning = true

  func run(backend: LiveBackend, skip: Bool) async {
    defer { isRunning = false }
    if !skip { await backend.discover() }
  }
}

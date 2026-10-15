import Darwin
import Foundation
import GatewayCore
import GatewayProtocol
import GatewayTransport

do {
  let settings = try GatewaySettingsStore()
  let backend = LiveBackend(settings: settings)
  let providerDiscovery = ProviderDiscovery()
  let management: ManagementListener? =
    CommandLine.arguments.contains("--foreground")
    ? nil : try ManagementListener(backend: backend, discovery: providerDiscovery)
  management?.start()
  let server = GatewayServer(backend: backend)
  #if DEBUG
    let skipDiscovery = CommandLine.arguments.contains("--no-discovery")
  #else
    let skipDiscovery = false
  #endif
  let discovery = Task { await providerDiscovery.run(backend: backend, skip: skipDiscovery) }
  let operation = Task { try await server.run() }
  signal(SIGTERM, SIG_IGN)
  signal(SIGINT, SIG_IGN)
  let sources = [SIGTERM, SIGINT].map { number -> DispatchSourceSignal in
    let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
    source.setEventHandler { operation.cancel() }
    source.resume()
    return source
  }
  do { try await operation.value } catch is CancellationError {}
  discovery.cancel()
  await backend.stop()
  management?.stop()
  for source in sources { source.cancel() }
} catch {
  FileHandle.standardError.write(Data((GatewayError.sanitized(error).message + "\n").utf8))
  exit(1)
}

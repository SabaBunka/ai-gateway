import Foundation
import GatewayConfiguration
import GatewayProtocol
import XCTest

@testable import AIGatewayService
@testable import GatewayCore

private struct EmptyCredentials: CredentialStorage {
  func read(provider: String) throws -> String { "" }
  func save(provider: String, value: String) throws {}
}

final class CodexExecutableTests: XCTestCase {
  private func executable() throws -> URL {
    let directory = URL(
      fileURLWithPath: "/private/tmp/ag-cli-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("Codex CLI")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    return executable
  }

  func test自動検出は実行可能な候補のパスを返す() throws {
    let valid = try executable()
    let missing = valid.deletingLastPathComponent().appendingPathComponent("missing")
    XCTAssertEqual(
      CodexRPCClient.executable(path: "", automaticCandidates: [missing.path, valid.path]), valid)
  }

  func test手動指定は自動検出より優先し空白を含むパスを保持する() throws {
    let manual = try executable()
    let automatic = try executable()
    XCTAssertEqual(
      CodexRPCClient.executable(path: manual.path, automaticCandidates: [automatic.path]), manual)
  }

  func test無効な手動指定を自動検出へ黙って切り替えない() throws {
    let automatic = try executable()
    XCTAssertNil(
      CodexRPCClient.executable(
        path: "/private/tmp/missing-cli-\(UUID().uuidString)", automaticCandidates: [automatic.path]
      ))
  }

  func test管理状態は保存したパスと検出結果を返し公開Provider一覧には含めない() async throws {
    let manual = try executable()
    let directory = manual.deletingLastPathComponent()
    let settings = try GatewaySettingsStore(url: directory.appendingPathComponent("settings.json"))
    var configuration = GatewaySettings()
    configuration.codexPath = manual.path
    let backend = LiveBackend(settings: settings, storage: EmptyCredentials())
    let discovery = ProviderDiscovery()
    let dispatcher = ManagementDispatcher(backend: backend, discovery: discovery)
    _ = try await dispatcher.perform("settings.save", params: .encode(configuration))
    let status = try await dispatcher.perform("status", params: .object([:]))
    XCTAssertEqual(status["providerDiscoveryInProgress"].bool, true)
    XCTAssertEqual(status["codexExecutable"]["configuredPath"].string, manual.path)
    XCTAssertEqual(status["codexExecutable"]["resolvedPath"].string, manual.path)
    XCTAssertEqual(status["codexExecutable"]["automatic"].bool, false)
    let publicProviders = try JSONValue.encode(await backend.providers())
    XCTAssertTrue((publicProviders.array ?? []).allSatisfy { $0["codexExecutable"] == .null })

    configuration.codexPath = ""
    await discovery.run(backend: backend, skip: true)
    _ = try await dispatcher.perform("settings.save", params: .encode(configuration))
    let automatic = try await dispatcher.perform("status", params: .object([:]))
    XCTAssertEqual(automatic["providerDiscoveryInProgress"].bool, false)
    XCTAssertEqual(automatic["codexExecutable"]["configuredPath"].string, "")
    XCTAssertEqual(automatic["codexExecutable"]["automatic"].bool, true)
  }
}

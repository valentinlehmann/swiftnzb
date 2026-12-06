//
//  ServerProbe.swift
//  DownloadEngine
//
//  A lightweight "can we connect + authenticate?" check for the server-setup UI.
//

import Foundation

public enum ServerProbe {
    public struct Failure: Sendable {
        public let reason: String
        /// The server couldn't be reached at all, which may just be the link being down.
        public let isConnectivity: Bool
    }

    /// Open, authenticate, and immediately close a connection. Returns nil on success or a
    /// human-readable reason on failure.
    public static func test(_ config: ServerConfig) async -> Failure? {
        let connection = NNTPConnection(config: config)
        do {
            try await connection.open()
            await connection.close()
            return nil
        } catch let error as NNTPError {
            await connection.close()
            let reason = switch error {
            case .authenticationFailed: "The server rejected the login. Check the username and password."
            case .badGreeting: "The server answered with something that isn't NNTP."
            case .connectionFailed(let detail): "Couldn't connect: \(detail)"
            case .timeout: "The connection timed out."
            default: "The connection failed (\(error))."
            }
            return Failure(reason: reason, isConnectivity: error.isTransient)
        } catch {
            await connection.close()
            return Failure(reason: error.localizedDescription, isConnectivity: false)
        }
    }
}

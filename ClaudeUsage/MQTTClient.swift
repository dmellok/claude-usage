import Foundation
import Network

enum MQTTPublisher {
    nonisolated static func publish(
        host: String,
        port: UInt16,
        topic: String,
        payload: Data,
        username: String?,
        password: String?
    ) async throws {
        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!,
            using: .tcp
        )

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.stateUpdateHandler = nil
                    cont.resume()
                case .failed(let error):
                    connection.stateUpdateHandler = nil
                    cont.resume(throwing: error)
                case .cancelled:
                    connection.stateUpdateHandler = nil
                    cont.resume(throwing: CancellationError())
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue(label: "mqtt"))
        }

        defer { connection.cancel() }

        let connectPacket = buildConnect(username: username, password: password)
        try await send(data: connectPacket, on: connection)
        let _ = try await receive(on: connection)

        let publishPacket = buildPublish(topic: topic, payload: payload)
        try await send(data: publishPacket, on: connection)

        let disconnect = Data([0xE0, 0x00])
        try await send(data: disconnect, on: connection)
    }

    // MARK: - Network IO

    nonisolated private static func send(data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            })
        }
    }

    nonisolated private static func receive(on connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            connection.receive(minimumIncompleteLength: 2, maximumLength: 1024) { data, _, _, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let data {
                    cont.resume(returning: data)
                } else {
                    cont.resume(throwing: MQTTError.noData)
                }
            }
        }
    }

    // MARK: - Packet Builders

    nonisolated private static func buildConnect(username: String?, password: String?) -> Data {
        var variableHeader: [UInt8] = []
        variableHeader += [0x00, 0x04] + Array("MQTT".utf8)
        variableHeader.append(0x04) // Protocol level 3.1.1
        var flags: UInt8 = 0x02 // Clean session
        if username != nil && !username!.isEmpty { flags |= 0x80 }
        if password != nil && !password!.isEmpty { flags |= 0x40 }
        variableHeader.append(flags)
        variableHeader += [0x00, 0x3C] // Keep alive 60s

        var payload: [UInt8] = []
        let clientID = "ClaudeUsage-\(ProcessInfo.processInfo.processIdentifier)"
        payload += encodeString(clientID)
        if let username, !username.isEmpty {
            payload += encodeString(username)
        }
        if let password, !password.isEmpty {
            payload += encodeString(password)
        }

        let remaining = variableHeader.count + payload.count
        return Data([0x10] + encodeLength(remaining) + variableHeader + payload)
    }

    nonisolated private static func buildPublish(topic: String, payload: Data) -> Data {
        let topicBytes = encodeString(topic)
        let remaining = topicBytes.count + payload.count
        return Data([0x30] + encodeLength(remaining) + topicBytes + Array(payload))
    }

    nonisolated private static func encodeString(_ string: String) -> [UInt8] {
        let utf8 = Array(string.utf8)
        return [UInt8(utf8.count >> 8), UInt8(utf8.count & 0xFF)] + utf8
    }

    nonisolated private static func encodeLength(_ length: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        var value = length
        repeat {
            var byte = UInt8(value % 128)
            value /= 128
            if value > 0 { byte |= 0x80 }
            bytes.append(byte)
        } while value > 0
        return bytes
    }
}

enum MQTTError: LocalizedError {
    case noData

    var errorDescription: String? {
        "MQTT: no response from broker"
    }
}

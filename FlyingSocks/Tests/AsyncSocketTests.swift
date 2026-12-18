//
//  AsyncSocketTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 22/02/2022.
//  Copyright © 2022 Simon Whitty. All rights reserved.
//
//  Distributed under the permissive MIT license
//  Get the latest version from here:
//
//  https://github.com/swhitty/FlyingFox
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

@testable import FlyingSocks
import Foundation
import Testing

struct AsyncSocketTests {

    @Test
    func socketReadsByte_WhenAvailable() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()

        async let d2 = s2.read()
        try await s1.write(Data([10]))
        let v2 = try await d2
        #expect(v2 == 10)

        try await s1.close()
        try await s2.close()
    }

    @Test
    func socketReadsChunk_WhenAvailable() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()

        async let d2 = s2.readString(length: 12)
        _ = Task {
            try await s1.writeString("Fish & Chips")
        }

        let text = try await d2
        #expect(text == "Fish & Chips")
    }

    @Test
    func socketWrite_WaitsWhenBufferIsFull() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        try s1.socket.setValue(1024, for: .sendBufferSize)

        let task = Task {
            try await s1.write(Data(repeating: 0x01, count: 8192))
        }

        _ = try await s2.read(bytes: 8192)
        try await task.value
    }

    @Test
    func socketWriteSpan_WritesBytes() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        let bytes = Array("Fish & Chips".utf8)[...]

        try await s1.write(bytes.span)

        #expect(try await s2.readString(length: 12) == "Fish & Chips")
        try await s1.close()
        try await s2.close()
    }

    @Test
    func socketWriteSpan_WritesNothing_WhenSpanIsEmpty() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        let bytes = [UInt8]()[...]

        // every byte of an empty span is already sent
        try await s1.write(bytes.span)

        try await s1.close()
        await #expect(throws: SocketError.disconnected) {
            try await s2.read()
        }
        try await s2.close()
    }

    @Test
    func socketWriteSpan_WaitsWhenBufferIsFull() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        try s1.socket.setValue(1024, for: .sendBufferSize)
        let bytes = (0..<1_000_000).map { UInt8(truncatingIfNeeded: $0) }

        let task = Task {
            let slice = bytes[...]
            try await s1.write(slice.span)
        }

        #expect(try await s2.read(bytes: bytes.count) == bytes)
        try await task.value
        try await s1.close()
        try await s2.close()
    }

    #if !canImport(WinSDK)
    @Test
    func socketWriteSpan_ThrowsDisconnected_WhenSocketIsClosedWhileBlocked() async throws {
        // the pool resumes a write waiting on a socket that closes with this error
        let (s1, s2) = try AsyncSocket.makePair(pool: DisconnectedPool())
        try s1.socket.setValue(1024, for: .sendBufferSize)
        let bytes = [UInt8](repeating: 0x01, count: 1_000_000)[...]

        await #expect(throws: SocketError.disconnected) {
            try await s1.write(bytes.span)
        }
        try s1.socket.close()
        try s2.socket.close()
    }
    #endif

    @Test
    func socketWriteSpan_Throws_WhenSocketIsNotConnected() async throws {
        let s1 = try await AsyncSocket.make()
        let bytes = Array("Fish".utf8)[...]

        await #expect(throws: SocketError.self) {
            try await s1.write(bytes.span)
        }
    }

    @Test
    func connected_ThrowsError_WhenConnectFails() async throws {
        await #expect(throws: SocketError.self) {
            _ = try await AsyncSocket.connected(
                to: sockaddr_un.unix(path: "/nonexistent/\(UUID().uuidString)"),
                pool: DisconnectedPool()
            )
        }
    }

    @Test(.disabled("problematic test as file descriptor can be re-opened by another parallel test"))
    func socketReadByte_ThrowsDisconnected_WhenSocketIsClosed() async throws {
        let s1 = try await AsyncSocket.make()
        try await s1.close()

        await #expect(throws: SocketError.self) {
            try await s1.read()
        }
    }

    @Test
    func socketRead0Byte_ReturnsEmptyArray() async throws {
        let s1 = try await AsyncSocket.make()

        let bytes = try await s1.read(bytes: 0)
        #expect(bytes == [])
    }

    @Test
    func socketReadByte_Throws_WhenSocketIsNotOpen() async throws {
        let s1 = try await AsyncSocket.make()

        await #expect(throws: SocketError.self) {
            try await s1.read()
        }
    }

    @Test
    func close_ResumesSuspendedRead_WithDisconnected() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()

        let read = Task { try await s1.read() }
        try await s1.waitUntilSuspended()

        // a closed descriptor silently leaves kqueue/epoll, so the pool must wake the suspended read
        try await s1.close()

        await #expect(throws: SocketError.disconnected) {
            try await read.value
        }
        try? await s2.close()
    }

    @Test(.disabled("problematic test as file descriptor can be re-opened by another parallel test"))
    func socketReadChunk_ThrowsDisconnected_WhenSocketIsClosed() async throws {
        let s1 = try await AsyncSocket.make()
        try await s1.close()

        await #expect(throws: SocketError.self) {
            try await s1.read(bytes: 5)
        }
    }

    @Test
    func socketReadChunk_Throws_WhenSocketIsNotOpen() async throws {
        let s1 = try await AsyncSocket.make()

        await #expect(throws: SocketError.self) {
            try await s1.read(bytes: 5)
        }
    }

    @Test(.disabled("problematic test as file descriptor can be re-opened by another parallel test"))
    func socketBytesReadChunk_Throws_WhenSocketIsClosed() async throws {
        let s1 = try await AsyncSocket.make()
        try await s1.close()

        let bytes = s1.bytes
        await #expect(throws: SocketError.self) {
            _ = try await bytes.nextBuffer(suggested: 1)
        }
    }

    @Test
    func socketBytesReadChunk_Throws_WhenSocketIsNotOpen() async throws {
        let s1 = try await AsyncSocket.make()

        let bytes = s1.bytes
        await #expect(throws: SocketError.self) {
            _ = try await bytes.nextBuffer(suggested: 1)
        }
    }

    @Test(.disabled("problematic test as file descriptor can be re-opened by another parallel test"))
    func socketWrite_ThrowsDisconnected_WhenSocketIsClosed() async throws {
        let s1 = try await AsyncSocket.make()
        try await s1.close()

        await #expect(throws: SocketError.disconnected) {
            try await s1.writeString("Fish")
        }
    }

    @Test
    func socketWrite_Throws_WhenSocketIsNotConnected() async throws {
        let s1 = try await AsyncSocket.make()

        await #expect(throws: SocketError.self) {
            try await s1.writeString("Fish")
        }
    }

    @Test(.disabled("problematic test as file descriptor can be re-opened by another parallel test"))
    func socket_Throws_WhenAlreadyClosed() async throws {
        let s1 = try await AsyncSocket.make()

        try await s1.close()
        await #expect(throws: SocketError.self) {
            try await s1.close()
        }
    }

    @Test
    func socketSequence_Ends_WhenDisconnected() async throws {
        let s1 = try AsyncSocket.makeListening(pool: DisconnectedPool())
        var sockets = s1.sockets
        #expect(
            try await sockets.next() == nil
        )
    }

#if !canImport(WinSDK)

    @Test
    func datagramSocketReceivesChunk_WhenAvailable() async throws {
        let (s1, s2, addr) = try await AsyncSocket.makeDatagramPair()

        async let d2: (any SocketAddress, [UInt8]) = s2.receive(atMost: 100)
        // TODO: calling send() on Darwin to an unconnected datagram domain
        // socket returns EISCONN
        #if canImport(Darwin)
        try await s1.write("Swift".data(using: .utf8)!)
        #else
        try await s1.send("Swift".data(using: .utf8)!, to: addr)
        #endif
        let v2 = try await d2
        #expect(String(data: Data(v2.1), encoding: .utf8) == "Swift")

        try await s1.close()
        try await s2.close()
        try? Socket.unlink(addr)
    }

    #if canImport(Darwin)
    @Test
    func messageSequence_sendsMessage_receivesTuple() async throws {
        let (socket, port) = try await AsyncSocket.makeLoopbackDatagram()

        async let received: (any SocketAddress, [UInt8]) = socket.receive(atMost: 100)

        let client = try await AsyncSocket.makeLoopbackDatagram().0
        let message = AsyncSocket.Message(peerAddress: .loopback(port: port), payload: "Chips 🍟")
        try await client.send(message: message)

        #expect(
            try await received.1 == Array("Chips 🍟".data(using: .utf8)!)
        )
    }
    #else
    @Test
    func sendMessage_receivesTuple() async throws {
        let (s1, s2, addr) = try await AsyncSocket.makeDatagramPair()
        async let received: (any SocketAddress, [UInt8]) = s2.receive(atMost: 100)

        let message = AsyncSocket.Message(peerAddress: addr, payload: "Shrimp 🦐")
        try await s1.send(message: message)

        #expect(
            try await received.1 == Array("Shrimp 🦐".data(using: .utf8)!)
        )
        try? await s1.close()
        try? await s2.close()
        try? Socket.unlink(addr)
    }
    #endif

    @Test
    func messageSequence_sendsData_receivesMessage() async throws {
        let (socket, port) = try await AsyncSocket.makeLoopbackDatagram()
        var messages = socket.messages

        async let received = messages.next()

        let client = try await AsyncSocket.makeLoopbackDatagram().0
        try await client.sendString("Fish 🐡", to: .loopback(port: port))

        #expect(
            try await received?.payloadString == "Fish 🐡"
        )
    }

    #if canImport(Darwin)
    @Test
    func messageSequence_sendsMessage_receivesMessage() async throws {
        let (socket, port) = try await AsyncSocket.makeLoopbackDatagram()
        var messages = socket.messages

        async let received = messages.next()

        let client = try await AsyncSocket.makeLoopbackDatagram().0
        let message = AsyncSocket.Message(peerAddress: .loopback(port: port), payload: "Chips 🍟")
        try await client.send(message: message)

        #expect(
            try await received?.payloadString == "Chips 🍟"
        )
    }
    #else
    @Test
    func sendMessage_receivesMessage() async throws {
        let (s1, s2, addr) = try await AsyncSocket.makeDatagramPair()

        async let received: AsyncSocket.Message = s2.receive(atMost: 100)

        let message = AsyncSocket.Message(peerAddress: addr, payload: "Shrimp 🦐")
        try await s1.send(message: message)

        #expect(
            try await received.payloadString == "Shrimp 🦐"
        )
        try? await s1.close()
        try? await s2.close()
        try? Socket.unlink(addr)
    }
    #endif

    @Test
    func receiveMessage_ParsesIPv6PacketInfo() async throws {
        // TVT-1131 regression: Socket.ipv6_pktinfo must match the cmsg_type
        // the kernel delivers for IPV6_RECVPKTINFO — on Darwin the RFC 3542
        // IPV6_PKTINFO (46), per <netinet6/in6.h>. Datagram sockets enable
        // pktinfo delivery in Socket.init, so a received Message carries the
        // parsed interface index and local (destination) address.
        let (server, port) = try await AsyncSocket.makeLoopbackDatagram()

        async let received: AsyncSocket.Message = server.receive(atMost: 100)

        let client = try await AsyncSocket.makeLoopbackDatagram().0
        try await client.send(Data("Peas 🫛".utf8), to: sockaddr_in6.loopback(port: port))

        let message = try await received
        #expect(try message.payloadString == "Peas 🫛")
        #expect(message.interfaceIndex != nil)
        let storage = try #require(message.localAddress).makeStorage()
        let sin6 = withUnsafeBytes(of: storage) { $0.load(as: sockaddr_in6.self) }
        let loopback = sockaddr_in6.loopback(port: 0).sin6_addr
        #expect(
            withUnsafeBytes(of: sin6.sin6_addr) { received in
                withUnsafeBytes(of: loopback) { received.elementsEqual($0) }
            }
        )
    }

    @Test
    func sendMessage_WithPacketInfo_RoundTripsDatagram() async throws {
        // TVT-1064 smoke test: sendmsg(2) accepts the corrected pktinfo
        // control message (Linux rejects a malformed level/type with EINVAL).
        // The values asserted below are receive-side pktinfo generated by the
        // kernel — on loopback they match regardless of whether the sender's
        // request was honored, so the exact cmsg level/type contract is
        // asserted in SocketTests.withPacketInfoControl_IP4_SetsPktInfoLevelAndType.
        // The localAddress argument exercises the source-address branch of
        // withPacketInfoControl; whether it is honored is TVT-1132.
        let (server, port) = try await AsyncSocket.makeLoopbackDatagramIP4()

        async let received: AsyncSocket.Message = server.receive(atMost: 100)

        let client = try await AsyncSocket.makeLoopbackDatagramIP4().0
        try await client.send(message: AsyncSocket.Message(
            peerAddress: sockaddr_in.inet(ip4: "127.0.0.1", port: port),
            payload: Data("Fish 🐡".utf8),
            localAddress: sockaddr_in.inet(ip4: "127.0.0.1", port: 0)
        ))

        let message = try await received
        #expect(try message.payloadString == "Fish 🐡")
        #expect(message.interfaceIndex != nil)
        let storage = try #require(message.localAddress).makeStorage()
        let sin = withUnsafeBytes(of: storage) { $0.load(as: sockaddr_in.self) }
        #expect(
            try sin.sin_addr.s_addr == sockaddr_in.inet(ip4: "127.0.0.1", port: 0).sin_addr.s_addr
        )
    }

    @Test
    func sendMessage_WithPacketInfoIPv6_RoundTripsDatagram() async throws {
        // TVT-1064 smoke test: sendmsg(2) accepts the corrected pktinfo
        // control message. The values asserted below are receive-side pktinfo
        // generated by the kernel — on loopback they match regardless of
        // whether the sender's request was honored, so the exact cmsg
        // level/type contract is asserted in
        // SocketTests.withPacketInfoControl_IP6_SetsPktInfoLevelAndType.
        let (server, port) = try await AsyncSocket.makeLoopbackDatagram()

        async let received: AsyncSocket.Message = server.receive(atMost: 100)

        // Select the outgoing interface via ipi6_ifindex — RFC 3542 §6.1.
        // A ::1 source address is not used here: on Darwin, sendmsg(2) then
        // fails with EADDRNOTAVAIL (observed during TVT-1064 execution).
        #if canImport(Darwin)
        let loopbackIndex = if_nametoindex("lo0")
        #else
        let loopbackIndex = if_nametoindex("lo")
        #endif
        // if_nametoindex(3): "If the specified interface does not exist, it
        // returns 0."
        try #require(loopbackIndex != 0)
        let client = try await AsyncSocket.makeLoopbackDatagram().0
        try await client.send(message: AsyncSocket.Message(
            peerAddress: sockaddr_in6.loopback(port: port),
            payload: Data("Chips 🍟".utf8),
            interfaceIndex: UInt32(loopbackIndex)
        ))

        let message = try await received
        #expect(try message.payloadString == "Chips 🍟")
        #expect(message.interfaceIndex != nil)
        let storage = try #require(message.localAddress).makeStorage()
        let sin6 = withUnsafeBytes(of: storage) { $0.load(as: sockaddr_in6.self) }
        let loopback = sockaddr_in6.loopback(port: 0).sin6_addr
        #expect(
            withUnsafeBytes(of: sin6.sin6_addr) { received in
                withUnsafeBytes(of: loopback) { received.elementsEqual($0) }
            }
        )
    }
#endif
}

extension AsyncSocket {

    static func make(domain: Int32 = AF_UNIX, type: SocketType = .stream) async throws -> AsyncSocket {
        try await make(pool: .client, domain: domain, type: type)
    }

    static func makeListening(pool: some AsyncSocketPool) throws -> AsyncSocket {
        let tempFile = try FileManager.default.makeTemporaryDirectory().appendingPathComponent("socket")
        let address = sockaddr_un.unix(path: tempFile.path)
        try? Socket.unlink(address)
        defer { try? Socket.unlink(address) }
        let socket = try Socket(domain: AF_UNIX, type: .stream)

        #if !canImport(WinSDK)
            try socket.setValue(true, for: .localAddressReuse)
        #endif

        try socket.bind(to: address)
        try socket.listen()
        return try AsyncSocket(socket: socket, pool: pool)
    }

    static func make(pool: some AsyncSocketPool,
                     domain: Int32 = AF_UNIX,
                     type: SocketType = .stream) throws -> AsyncSocket {
        let socket = try Socket(domain: domain, type: type)
        return try AsyncSocket(socket: socket, pool: pool)
    }

    static func makeLoopbackDatagram() async throws -> (AsyncSocket, port: UInt16) {
        let socket = try await AsyncSocket.make(domain: AF_INET6, type: .datagram)
        try socket.socket.bind(to: .loopback(port: 0))
        guard case let .ip6(_, port: port) = try socket.socket.sockname() else {
            fatalError()
        }
        return (socket, port)
    }

    static func makeLoopbackDatagramIP4() async throws -> (AsyncSocket, port: UInt16) {
        let socket = try await AsyncSocket.make(domain: AF_INET, type: .datagram)
        try socket.socket.bind(to: .inet(ip4: "127.0.0.1", port: 0))
        guard case let .ip4(_, port: port) = try socket.socket.sockname() else {
            fatalError()
        }
        return (socket, port)
    }

#if !canImport(WinSDK)
    static func makeDatagramPair() async throws -> (AsyncSocket, AsyncSocket, sockaddr_un) {
        let socketPair = try await makePair(pool: .client, type: .datagram)
        let endpoint = try FileManager.default.makeTemporaryDirectory().appendingPathComponent("socket")
        let addr = sockaddr_un.unix(path: endpoint.path)

        try socketPair.1.socket.bind(to: addr)
#if canImport(Darwin)
        try await socketPair.0.connect(to: addr)
#endif

        return (socketPair.0, socketPair.1, addr)
    }
#endif

    static func makePair() async throws -> (AsyncSocket, AsyncSocket) {
        try await makePair(pool: .client, type: .stream)
    }

    func writeString(_ string: String) async throws {
        try await write(string.data(using: .utf8)!)
    }

    func readString(length: Int) async throws -> String {
        let bytes = try await read(bytes: length)
        guard let string = String(data: Data(bytes), encoding: .utf8) else {
            throw SocketError.makeFailed("Read")
        }
        return string
    }

    func sendString(_ string: String, to address: some SocketAddress) async throws {
        try await send(string.data(using: .utf8)!, to:address)
    }
}

private extension AsyncSocket.Message {

    var payloadString: String {
        get throws {
            guard let text = String(data: payload, encoding: .utf8) else {
                throw SocketError.disconnected
            }
            return text
        }
    }

    init(peerAddress: some SocketAddress, payload: String) {
        self.init(
            peerAddress: peerAddress,
            payload: payload.data(using: .utf8)!
        )
    }
}

struct DisconnectedPool: AsyncSocketPool {

    func prepare() async throws { }

    func run() async throws { }

    func suspendSocket(_ socket: FlyingSocks.Socket, untilReadyFor events: FlyingSocks.Socket.Events) async throws {
        throw SocketError.disconnected
    }
}

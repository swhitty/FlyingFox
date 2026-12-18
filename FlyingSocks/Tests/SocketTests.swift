//
//  SocketTests.swift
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

struct SocketTests {

    @Test
    func socketType_init() throws {
        #expect(try SocketType(rawValue: Socket.stream) == .stream)
        #expect(try SocketType(rawValue: Socket.datagram) == .datagram)
        #expect(throws: (any Error).self) {
            try SocketType(rawValue: -1)
        }
    }

    @Test
    func socketType_rawValue() {
        #expect(SocketType.stream.rawValue == Socket.stream)
        #expect(SocketType.datagram.rawValue == Socket.datagram)
    }

    @Test
    func getSocketType_stream() throws {
        #expect(
            try Socket(domain: AF_INET).socketType == .stream
        )
        #expect(
            try Socket(domain: AF_INET6).socketType == .stream
        )
        #expect(
            try Socket(domain: AF_UNIX).socketType == .stream
        )
        #expect(
            try Socket(domain: AF_INET, type: .stream).socketType == .stream
        )
        #expect(
            try Socket(domain: AF_INET, type: .stream).socketType == .stream
        )
        #expect(
            try Socket(domain: AF_INET, type: .stream).socketType == .stream
        )
    }

    @Test
    func getSocketType_datagram() throws {
        #expect(
            try Socket(domain: AF_INET, type: .datagram).socketType == .datagram
        )
        #expect(
            try Socket(domain: AF_INET, type: .datagram).socketType == .datagram
        )
        #expect(
            try Socket(domain: AF_INET, type: .datagram).socketType == .datagram
        )
    }

    @Test
    func socketEvents() {
        #expect("\(Socket.Events.read)" == "[read]")
        #expect("\(Socket.Events.write)" == "[write]")
        #expect("\([.read, .write] as Socket.Events)" == "[read, write]")
        #expect("\([] as Socket.Events)" == "[]")
    }

    @Test
    func socketEvents_AreAnOptionSet() {
        let events: Socket.Events = [.read, .write]

        #expect(Socket.Events.read.union(.write) == events)
        #expect(events.contains(.read))
        #expect(events.contains(.write))
        #expect(events.subtracting(.read) == .write)
        #expect(events.subtracting(events).isEmpty)
        #expect(!Socket.Events.read.contains(.write))
        #expect(Socket.Events.read.isDisjoint(with: .write))
        #expect(Set([Socket.Events.read, .write, .read]).count == 2)
    }

    @Test
    func socketEvents_Connection() {
        #if canImport(CSystemLinux)
        #expect(Socket.Events.connection == .read)
        #else
        #expect(Socket.Events.connection == [.read, .write])
        #endif
    }

    @Test
    func socketReads_DataThatIsSent() throws {
        let (s1, s2) = try Socket.makeNonBlockingPair()

        let data = Data([10, 20])
        _ = try s1.write(data, from: data.startIndex)

        #expect(try s2.read() == 10)
        #expect(try s2.read() == 20)
    }

    @Test
    func socketRead_ThrowsBlocked_WhenNoDataIsAvailable() throws {
        let (s1, s2) = try Socket.makeNonBlockingPair()

        #expect(throws: SocketError.blocked) {
            try s1.read()
        }

        try s1.close()
        try s2.close()
    }

    @Test
    func socketReadsIntoSpan_AfterItsElements() throws {
        let (s1, s2) = try Socket.makeNonBlockingPair()
        _ = try s1.write(Data([1, 2, 3, 4, 5]))

        var bytes: [UInt8] = [0]
        try bytes.append(addingCapacityIfAvailable: 4) { (span) throws in
            span.append(9)
            try s2.read(into: &span)
        }
        #expect(bytes == [0, 9, 1, 2, 3])

        try bytes.append(addingCapacityIfAvailable: 4) { (span) throws in
            try s2.read(into: &span)
        }
        #expect(bytes == [0, 9, 1, 2, 3, 4, 5])

        #expect(throws: SocketError.blocked) {
            try bytes.append(addingCapacityIfAvailable: 4) { (span) throws in
                try s2.read(into: &span)
            }
        }
        #expect(bytes.count == 7)

        try s1.close()
        try s2.close()
    }

    @Test
    func socketReadIntoSpan_Throws_WhenSpanIsFull() throws {
        let (s1, s2) = try Socket.makeNonBlockingPair()
        _ = try s1.write(Data([1, 2]))

        var bytes = [UInt8]()
        #expect(throws: SocketError.failed(type: "Read", errno: EINVAL, message: "No free capacity")) {
            try bytes.append(addingCapacityIfAvailable: 1) { (span) throws in
                span.append(0)
                try s2.read(into: &span)
            }
        }

        // the bytes are still there to be read
        #expect(try s2.read() == 1)

        try s1.close()
        try s2.close()
    }

    @Test
    func socketRead_ThrowsDisconnected_WhenPeerIsClosed() throws {
        // Reading s1 after closing it would use a descriptor that a test running in parallel
        // may already have been given, and a blocking one would hang the read.
        let (s1, s2) = try Socket.makeNonBlockingPair()
        defer { try? s1.close() }
        try s2.close()

        #expect(throws: SocketError.disconnected) {
            try s1.read()
        }
    }

    #if !canImport(WinSDK)
    // Not a good test on Windows, unfortunately:
    // https://groups.google.com/g/microsoft.public.win32.programmer.networks/c/rBg0a8oERGQ/m/AvVOd-BIHhMJ
    // "If necessary, Winsock can buffer significantly more than the SO_SNDBUF buffer size."

    @Test
    func socketWrite_ThrowsBlocked_WhenBufferIsFull() throws {
        let (s1, s2) = try Socket.makeNonBlockingPair()
        try s1.setValue(1024, for: .sendBufferSize)
        let data = Data(repeating: 0x01, count: 8192)
        let sent = try s1.write(data, from: data.startIndex)

        #expect(throws: SocketError.blocked) {
            try s1.write(data, from: sent)
        }

        try s1.close()
        try s2.close()
    }
    #endif

    @Test
    func socketWriteSpan_WritesBytes() throws {
        let (s1, s2) = try Socket.makeNonBlockingPair()
        let bytes = Array("Fish & Chips".utf8)[...]

        let sent = try s1.write(bytes.span)

        #expect(sent == 12)
        #expect(try s2.read(atMost: 100) == Array(bytes))
        try s1.close()
        try s2.close()
    }

    @Test
    func socketWriteSpan_Throws_WhenSpanIsEmpty() throws {
        let (s1, s2) = try Socket.makeNonBlockingPair()
        let bytes = Array("Fish".utf8)[...]

        // an empty span of storage that has bytes, and one that has no storage
        #expect(throws: SocketError.failed(type: "Write", errno: EINVAL, message: "No bytes to write")) {
            let empty = bytes.prefix(0)
            _ = try s1.write(empty.span)
        }
        #expect(throws: SocketError.failed(type: "Write", errno: EINVAL, message: "No bytes to write")) {
            _ = try s1.write(Span())
        }
        #expect(throws: SocketError.blocked) {
            try s2.read()
        }
        try s1.close()
        try s2.close()
    }

    #if !canImport(WinSDK)
    @Test
    func socketWriteSpan_WritesPart_WhenBufferFills() throws {
        let (s1, s2) = try Socket.makeNonBlockingPair()
        try s1.setValue(1024, for: .sendBufferSize)
        let bytes = [UInt8](repeating: 0x01, count: 1_000_000)[...]

        let sent = try s1.write(bytes.span)

        #expect(sent > 0)
        #expect(sent < bytes.count)
        #expect(throws: SocketError.blocked) {
            let remaining = bytes.dropFirst(sent)
            _ = try s1.write(remaining.span)
        }
        try s1.close()
        try s2.close()
    }
    #endif

    @Test
    func socketWriteSpan_ThrowsDisconnected_WhenSocketIsClosed() throws {
        // a closed descriptor may already belong to a test running in parallel; an invalid
        // one fails the same way
        let socket = Socket(file: .invalid)
        let bytes = Array("Fish".utf8)[...]

        #expect(throws: SocketError.disconnected) {
            _ = try socket.write(bytes.span)
        }
    }

    @Test
    func socketWriteSpan_Throws_WhenSocketIsNotConnected() throws {
        let s1 = try Socket(domain: AF_UNIX, type: .stream)
        let bytes = Array("Fish".utf8)[...]

        #expect(throws: SocketError.self) {
            _ = try s1.write(bytes.span)
        }
        try s1.close()
    }

    @Test
    func socketWrite_Throws_WhenSocketIsNotConnected() async throws {
        let s1 = try Socket(domain: AF_UNIX, type: .stream)
        let data = Data(repeating: 0x01, count: 100)
        #expect(throws: SocketError.self) {
            try s1.write(data, from: data.startIndex)
        }
        try s1.close()
    }

    @Test
    func socket_Sets_And_Gets_ReceiveBufferSize() throws {
        let socket = try Socket(domain: AF_UNIX, type: .stream)

        try socket.setValue(2048, for: .receiveBufferSize)
#if canImport(Darwin) || canImport(WinSDK)
        #expect(try socket.getValue(for: .receiveBufferSize) == Int32(2048))
#else
        // Linux kernel doubles this value (to allow space for bookkeeping overhead)
        #expect(try socket.getValue(for: .receiveBufferSize) >= Int32(4096))
#endif
    }

    @Test
    func socket_Sets_And_Gets_SendBufferSizeOption() throws {
        let socket = try Socket(domain: AF_UNIX, type: .stream)

        try socket.setValue(2048, for: .sendBufferSize)
#if canImport(Darwin) || canImport(WinSDK)
        #expect(try socket.getValue(for: .sendBufferSize) == Int32(2048))
#else
        // Linux kernel doubles this value (to allow space for bookkeeping overhead)
        #expect(try socket.getValue(for: .sendBufferSize) >= Int32(4096))
#endif
    }

    @Test
    func socket_Sets_And_Gets_TCPNoDelayOption() throws {
        let socket = try Socket(domain: AF_INET, type: .stream)

        try socket.setValue(true, for: .tcpNoDelay)
        #expect(try socket.getValue(for: .tcpNoDelay))

        try socket.setValue(false, for: .tcpNoDelay)
        #expect(try socket.getValue(for: .tcpNoDelay) == false)
    }

    @Test
    func socket_Sets_And_Gets_BoolOption() throws {
        let socket = try Socket(domain: AF_UNIX, type: .stream)

        try socket.setValue(true, for: .localAddressReuse)
        #expect(try socket.getValue(for: .localAddressReuse))

        try socket.setValue(false, for: .localAddressReuse)
        #expect(try socket.getValue(for: .localAddressReuse) == false)
    }

    #if canImport(WinSDK)
    @Test
    func windows_wsa_startup_succeeds() {
        let status = WSALifecycle.startup()
        #expect(status.isStarted)
        #expect(status.acceptedVersion == WSALifecycle.minimumRequiredVersion)
        #expect(status == WSALifecycle.status)
    }

    // Windows only supports setting O_NONBLOCK, and currently can't retrieve whether it's been set :)
    @Test
    func socket_Throws_On_Get_Flags() throws {
        let socket = try Socket(domain: AF_UNIX, type: .stream)

        try socket.setFlags(.append) // this is "OK", but actually won't set the flag
        #expect(throws: SocketError.self) { try socket.flags.contains(.append) }
    }
    #else
    @Test
    func socket_Sets_And_Gets_Flags() throws {
        let socket = try Socket(domain: AF_UNIX, type: .stream)
        #expect(try socket.flags.contains(.append) == false)

        try socket.setFlags(.append)
        #expect(try socket.flags.contains(.append))
    }
    #endif

    @Test
    func socketAccept_ThrowsError_WhenInvalid() {
        let socket = Socket.invalid()
        #expect(throws: SocketError.self) {
            try socket.accept()
        }
    }

    @Test
    func socketConnect_ThrowsError_WhenInvalid() {
        let socket = Socket.invalid()
        #expect(throws: SocketError.self) {
            try socket.connect(to: .unix(path: "test"))
        }
    }

    @Test
    func socketConnect_ToStorage() throws {
        let server = try Socket(domain: AF_INET, type: .datagram)
        defer { try? server.close() }
        try server.bind(to: .inet(ip4: "127.0.0.1", port: 0))
        guard case let .ip4(_, port: port) = try server.sockname() else {
            Issue.record("expected an IPv4 address")
            return
        }

        let client = try Socket(domain: AF_INET, type: .datagram)
        defer { try? client.close() }
        let storage = try sockaddr_in.inet(ip4: "127.0.0.1", port: port).makeStorage()
        try client.connect(to: storage)

        #expect(try client.remotePeer() == .ip4("127.0.0.1", port: port))
    }

    @Test
    func socketConnect_RecognisesBlockedErrnos() {
        #if canImport(WinSDK)
        #expect(Socket.connectErrnoIsBlocked(WSAEINPROGRESS))
        #expect(Socket.connectErrnoIsBlocked(WSAEWOULDBLOCK))
        #expect(Socket.connectErrnoIsBlocked(WSAEALREADY))
        #else
        #expect(Socket.connectErrnoIsBlocked(EINPROGRESS))
        #expect(Socket.connectErrnoIsBlocked(EWOULDBLOCK))
        #expect(Socket.connectErrnoIsBlocked(EALREADY))
        #endif
    }

    @Test
    func socketClose_ThrowsError_WhenInvalid() {
        let socket = Socket.invalid()
        #expect(throws: SocketError.self) {
            try socket.close()
        }
    }

    @Test
    func socketListen_ThrowsError_WhenInvalid() {
        let socket = Socket.invalid()
        #expect(throws: SocketError.self) {
            try socket.listen()
        }
    }

    @Test
    func socketListen_LeavesSocketOpen_WhenListenFails() throws {
        // datagram sockets do not support listen()
        let socket = try Socket(domain: AF_INET, type: .datagram)
        #expect(throws: SocketError.self) {
            try socket.listen()
        }
        #expect(throws: Never.self) {
            try socket.close()
        }
    }

    @Test
    func socketBind_ToINET() throws {
        let socket = try Socket(domain: AF_INET, type: .stream)
        try socket.setValue(true, for: .localAddressReuse)
        let address = Socket.makeAddressINET(port:5050)
        #expect(throws: Never.self) {
            try socket.bind(to: address)
        }

        try? socket.close()
    }

    @Test
    func socketBind_ToINET6_ThrowsError_WhenInvalid() {
        let socket = Socket.invalid()
        let address = Socket.makeAddressINET6(port: 8080)
        #expect(throws: SocketError.self) {
            try socket.bind(to: address)
        }
    }

    @Test
    func socketBind_ToStorage_ThrowsError_WhenInvalid() {
        let socket = Socket.invalid()
        let address = Socket.makeAddressINET6(port: 8080)
        #expect(throws: SocketError.self) {
            try socket.bind(to: address)
        }
    }

    @Test
    func socketGetOption_ThrowsError_WhenInvalid() {
        let socket = Socket.invalid()
        #expect(throws: SocketError.self) {
            _ = try socket.getValue(for: .localAddressReuse)
        }
    }

    @Test
    func socketSetOption_ThrowsError_WhenInvalid() {
        let socket = Socket.invalid()
        #expect(throws: SocketError.self) {
            try socket.setValue(true, for: .localAddressReuse)
        }
    }

    @Test
    func socketGetFlags_ThrowsError_WhenInvalid() {
        let socket = Socket.invalid()
        #expect(throws: SocketError.self) {
            _ = try socket.flags
        }
    }

    @Test
    func socketSetFlags_ThrowsError_WhenInvalid() {
        let socket = Socket.invalid()
        #expect(throws: SocketError.self) {
            try socket.setFlags(.nonBlocking)
        }
    }

    @Test
    func socketRemotePeer_ThrowsError_WhenInvalid() {
        let socket = Socket.invalid()
        #expect(throws: SocketError.self) {
            try socket.remotePeer()
        }
    }

    @Test
    func socket_sockname_ThrowsError_WhenInvalid() {
        let socket = Socket.invalid()
        #expect(throws: SocketError.self) {
            try socket.sockname()
        }
    }

    @Test
    func ntop_ThrowsError_WhenBufferIsTooSmall() {
        var addr = Socket.makeAddressINET6(port: 8080)
        let maxLength = socklen_t(1)
        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: Int(maxLength))
        #expect(throws: SocketError.self) {
            try Socket.inet_ntop(AF_INET6, &addr.sin6_addr, buffer, maxLength)
        }
    }

    @Test
    func makes_datagram_ip4() throws {
        let socket = try Socket(domain: Int32(sa_family_t(AF_INET)), type: .datagram)

        #expect(
            try socket.getValue(for: .packetInfoIP) == true
        )
    }

    @Test
    func makes_datagram_ip6() throws {
        let socket = try Socket(domain: Int32(sa_family_t(AF_INET6)), type: .datagram)

        #expect(
            try socket.getValue(for: .packetInfoIPv6) == true
        )
    }

    #if !canImport(WinSDK)
    @Test
    func withPacketInfoControl_IP4_SetsPktInfoLevelAndType() {
        // TVT-1064 regression: cmsg_level must identify the originating
        // protocol and cmsg_type the protocol-specific option — not
        // SOL_SOCKET with a protocol number in the type field. macOS SDK
        // <netinet/in.h>: "#define IP_PKTINFO 26 /* get pktinfo on recv
        // socket, set src on sent dgram */"; ip(7) on Linux.
        let (level, type) = Socket.withPacketInfoControl(
            family: sa_family_t(AF_INET),
            interfaceIndex: nil,
            address: nil
        ) { header, _ in
            (header?.pointee.cmsg_level, header?.pointee.cmsg_type)
        }
        #expect(level == Int32(IPPROTO_IP))
        #expect(type == Int32(IP_PKTINFO))
    }

    @Test
    func withPacketInfoControl_IP6_SetsPktInfoLevelAndType() {
        // TVT-1064 regression: RFC 3542 §6 — "the socket option and cmsghdr
        // level will be IPPROTO_IPV6, the type will be IPV6_PKTINFO".
        // The non-nil address exercises the source-address copy branch.
        let (level, type) = Socket.withPacketInfoControl(
            family: sa_family_t(AF_INET6),
            interfaceIndex: nil,
            address: sockaddr_in6.loopback(port: 0)
        ) { header, _ in
            (header?.pointee.cmsg_level, header?.pointee.cmsg_type)
        }
        #expect(level == Int32(IPPROTO_IPV6))
        #if canImport(Darwin)
        // macOS SDK <netinet6/in6.h>: "#define IPV6_3542PKTINFO 46
        // /* in6_pktinfo; send if, src addr */". IPV6_PKTINFO is gated
        // behind __APPLE_USE_RFC_3542, which Swift cannot define.
        #expect(type == 46)
        #else
        #expect(type == Int32(IPV6_PKTINFO))
        #endif
    }

    @Test
    func withPacketInfoControl_IP4_SetsSourceAddressInSpecDst() throws {
        // ip(7): sendmsg(2) takes the source address from ipi_spec_dst; ipi_addr is the
        // destination of a received packet. The address is also passed as a
        // sockaddr_storage, which an existential holds boxed rather than inline.
        let loopback = try sockaddr_in.inet(ip4: "127.0.0.1", port: 0)
        for address in [loopback as any SocketAddress, loopback.makeStorage()] {
            let info = Socket.withPacketInfoControl(
                family: sa_family_t(AF_INET),
                interfaceIndex: 7,
                address: address
            ) { header, _ in
                UnsafeRawPointer(header!)
                    .advanced(by: MemoryLayout<cmsghdr>.size)
                    .loadUnaligned(as: in_pktinfo.self)
            }
            #expect(info.ipi_spec_dst.s_addr == loopback.sin_addr.s_addr)
            #expect(info.ipi_addr.s_addr == 0)
            #expect(info.ipi_ifindex == 7)
        }
    }

    @Test
    func withPacketInfoControl_IP6_SetsSourceAddress() {
        // RFC 3542 §6.1: on output, ipi6_addr is the source address. A sockaddr_in6 is too
        // large to be held inline in an existential, so this also checks the address is
        // read from the value, not from the existential's own storage.
        let loopback = sockaddr_in6.loopback(port: 0)
        for address in [loopback as any SocketAddress, loopback.makeStorage()] {
            let info = Socket.withPacketInfoControl(
                family: sa_family_t(AF_INET6),
                interfaceIndex: 7,
                address: address
            ) { header, _ in
                UnsafeRawPointer(header!)
                    .advanced(by: MemoryLayout<cmsghdr>.size)
                    .loadUnaligned(as: in6_pktinfo.self)
            }
            #expect(
                withUnsafeBytes(of: info.ipi6_addr) { Array($0) } ==
                    withUnsafeBytes(of: loopback.sin6_addr) { Array($0) }
            )
            #expect(info.ipi6_ifindex == 7)
        }
    }
    #endif
}

extension Socket.Flags {
    static let append = Socket.Flags(rawValue: O_APPEND)
}

private extension Socket {
    init(file: FileDescriptorType) {
        self.init(file: .init(rawValue: file))
    }

    static func invalid() -> Socket {
        #if canImport(WinSDK)
        self.init(file: .init(rawValue: INVALID_SOCKET))
        #else
        self.init(file: .init(rawValue: -1))
        #endif
    }
}

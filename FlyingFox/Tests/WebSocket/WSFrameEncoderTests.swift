//
//  WSFrameEncoderTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 16/03/2022.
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

@testable import FlyingFox
@testable import FlyingSocks
import Foundation
import Testing

struct WSFrameEncoderTests {

    @Test
    func encodeFrame0() {
        var frame = WSFrame.make(fin: false,
                                 rsv1: false,
                                 rsv2: false,
                                 rsv3: false,
                                 opcode: .continuation,
                                 mask: nil)

        #expect(
            WSFrameEncoder.encodeFrame0(frame) == 0b00000000
        )

        frame.fin = true
        #expect(
            WSFrameEncoder.encodeFrame0(frame) == 0b10000000
        )
        frame.rsv1 = true
        #expect(
            WSFrameEncoder.encodeFrame0(frame) == 0b11000000
        )

        frame.rsv2 = true
        #expect(
            WSFrameEncoder.encodeFrame0(frame) == 0b11100000
        )

        frame.rsv3 = true
        #expect(
            WSFrameEncoder.encodeFrame0(frame) == 0b11110000
        )
        frame.opcode = .text
        #expect(
            WSFrameEncoder.encodeFrame0(frame) == 0b11110001
        )
        frame.opcode = .pong
        #expect(
            WSFrameEncoder.encodeFrame0(frame) == 0b11111010
        )
    }

    @Test
    func encodeFrame1() {
        #expect(
            WSFrameEncoder.encodeLength(0b00011001, hasMask: false) == [0b00011001]
        )
        #expect(
            WSFrameEncoder.encodeLength(0b00011001, hasMask: true) == [0b10011001]
        )
        #expect(
            WSFrameEncoder.encodeLength(Int(UInt16.max), hasMask: false).first == 0b01111110
        )
        #expect(
            WSFrameEncoder.encodeLength(Int(UInt16.max), hasMask: true).first == 0b11111110
        )
        #expect(
            WSFrameEncoder.encodeLength(Int(UInt16.max) + 1, hasMask: false).first == 0b01111111
        )
        #expect(
            WSFrameEncoder.encodeLength(Int(UInt16.max) + 1, hasMask: true).first == 0b11111111
        )
    }

    @Test
    func encodeLength() {
        #expect(
            WSFrameEncoder.encodeLength(125, hasMask: false).count == 1
        )
        #expect(
            WSFrameEncoder.encodeLength(126, hasMask: false).count == 3
        )
        #expect(
            WSFrameEncoder.encodeLength(Int(UInt16.max), hasMask: false).count == 3
        )
        #expect(
            WSFrameEncoder.encodeLength(Int(UInt16.max) + 1, hasMask: false).count == 9
        )
    }

    @Test
    func encodePayload() {
        #expect(
            WSFrameEncoder.encodePayload(Data([0x01, 0x02]), mask: nil) == Data([0x01, 0x02])
        )
        #expect(
            WSFrameEncoder.encodePayload(
                Data([0x01, 0x02, 0x03, 0x04]),
                mask: .init(m1: 0xFF, m2: 0xFF, m3: 0xFF, m4: 0xFF)
            ) == Data([0xFF, 0xFF, 0xFF, 0xFF, 0xFE, 0xFD, 0xFC, 0xFB])
        )
    }

    @Test
    func encodeFrame() {
        let frame = WSFrame.make(fin: true,
                                 opcode: .text,
                                 payload: "Abc".data(using: .utf8)!)

        #expect(
            WSFrameEncoder.encodeFrame(frame) == Data([
                0b10000001, 3, .ascii("A"), .ascii("b"), .ascii("c")
            ])
        )
    }

    @Test
    func decodeFrame() async throws {
        #expect(
            try await WSFrameEncoder.decodeFrame(0b10000001, 3, .ascii("A"), .ascii("b"), .ascii("c")) == .make(
                fin: true,
                opcode: .text,
                payload: "Abc".data(using: .utf8)!
            )
        )
    }

    @Test
    func decodeFrame_PreservesMask() async throws {
        // RFC 6455 §5.1 — the mask is preserved so servers can detect unmasked
        // client frames; the payload is stored unmasked.
        // "Abc" masked with 0x1 0x2 0x3 0x4 → 0x40 0x60 0x60.
        #expect(
            try await WSFrameEncoder.decodeFrame(0b10000001, 0b10000011, 0x1, 0x2, 0x3, 0x4, 0x40, 0x60, 0x60) == .make(
                fin: true,
                opcode: .text,
                mask: .mock,
                payload: "Abc".data(using: .utf8)!
            )
        )
    }

    @Test
    func decodeClientFrame_ThrowsWhenUnmasked() async {
        // RFC 6455 §5.1: "The server MUST close the connection upon receiving
        // a frame that is not masked."
        await #expect(throws: WSFrameEncoder.Error.self) {
            try await WSFrameEncoder.decodeClientFrame(0b10000001, 3, .ascii("A"), .ascii("b"), .ascii("c"))
        }
    }

    @Test
    func decodeClientFrame_ClearsMask() async throws {
        // Handlers observe unmasked frames so they can safely echo them —
        // "A server MUST NOT mask any frames that it sends to the client." (§5.1)
        #expect(
            try await WSFrameEncoder.decodeClientFrame(0b10000001, 0b10000011, 0x1, 0x2, 0x3, 0x4, 0x40, 0x60, 0x60) == .make(
                fin: true,
                opcode: .text,
                payload: "Abc".data(using: .utf8)!
            )
        )
    }

    @Test
    func decodeFrame_ThrowsError_WhenPayloadExceedsMaxSize() async throws {
        // The declared length is checked before the payload is read, so the
        // frame is rejected although none of its 256 payload bytes are present.
        do {
            _ = try await WSFrameEncoder.decodeFrame(0b10000001, 0x7E, 0x01, 0x00, maxPayloadSize: 255)
            Issue.record("Expected error")
        } catch let error as WSFrameEncoder.Error {
            #expect(error.closeCode == .messageTooBig)
        }
    }

    @Test
    func decodeFrame_DecodesPayload_WhenAtMaxSize() async throws {
        #expect(
            try await WSFrameEncoder.decodeFrame(0b10000001, 3, .ascii("A"), .ascii("b"), .ascii("c"), maxPayloadSize: 3) == .make(
                fin: true,
                opcode: .text,
                payload: "Abc".data(using: .utf8)!
            )
        )
    }

    @Test
    func decodeFrame0() {
        #expect(
            WSFrameEncoder.decodeFrame(from: 0b10000000) == .make(
                fin: true,
                rsv1: false,
                rsv2: false,
                rsv3: false,
                opcode: .continuation
            )
        )
        #expect(
            WSFrameEncoder.decodeFrame(from: 0b01000000) == .make(
                fin: false,
                rsv1: true,
                rsv2: false,
                rsv3: false,
                opcode: .continuation
            )
        )
        #expect(
            WSFrameEncoder.decodeFrame(from: 0b10100000) == .make(
                fin: true,
                rsv1: false,
                rsv2: true,
                rsv3: false,
                opcode: .continuation
            )
        )
        #expect(
            WSFrameEncoder.decodeFrame(from: 0b11110001) == .make(
                fin: true,
                rsv1: true,
                rsv2: true,
                rsv3: true,
                opcode: .text
            )
        )
        #expect(
            WSFrameEncoder.decodeFrame(from: 0b11110010) == .make(
                fin: true,
                rsv1: true,
                rsv2: true,
                rsv3: true,
                opcode: .binary
            )
        )
        #expect(
            WSFrameEncoder.decodeFrame(from: 0b11111000) == .make(
                fin: true,
                rsv1: true,
                rsv2: true,
                rsv3: true,
                opcode: .close
            )
        )
        #expect(
            WSFrameEncoder.decodeFrame(from: 0b11111001) == .make(
                fin: true,
                rsv1: true,
                rsv2: true,
                rsv3: true,
                opcode: .ping
            )
        )

        #expect(
            WSFrameEncoder.decodeFrame(from: 0b11111010) == .make(
                fin: true,
                rsv1: true,
                rsv2: true,
                rsv3: true,
                opcode: .pong
            )
        )
    }

    @Test
    func decodeLength() async throws {
        #expect(
            try await WSFrameEncoder.decodeLength(0x00) == 0
        )
        #expect(
            try await WSFrameEncoder.decodeLength(0x01) == 1
        )
        #expect(
            try await WSFrameEncoder.decodeLength(0x7D) == 125
        )
        #expect(
            try await WSFrameEncoder.decodeLength(0x7E, 0x00, 0x7E) == 126
        )
        #expect(
            try await WSFrameEncoder.decodeLength(0x7E, 0x00, 0xFF) == 0x00FF
        )
        #expect(
            try await WSFrameEncoder.decodeLength(0x7E, 0xFF, 0x00) == 0xFF00
        )
        #expect(
            try await WSFrameEncoder.decodeLength(0x7E, 0xFF, 0xFF) == 0xFFFF
        )
        #expect(
            try await WSFrameEncoder.decodeLength(0x7F, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00) == 0x00010000
        )
        #expect(
            try await WSFrameEncoder.decodeLength(0x7F, 0x00, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF) == 0x0099AABBCCDDEEFF
        )
        #expect(
            try await WSFrameEncoder.decodeLength(0x7F, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF) == Int.max
        )
        #expect(
            try await WSFrameEncoder.decodeLength(0x80, 0x00, 0x00, 0x00, 0x00) == 0x00
        )
        #expect(
            try await WSFrameEncoder.decodeLength(0xFE, 0x00, 0x7E, 0x00, 0x00, 0x00, 0x00) == 0x7E
        )
        #expect(
            try await WSFrameEncoder.decodeLength(0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x7F, 0x00, 0x00, 0x00, 0x00) == 0x7F
        )
    }

    @Test
    func decodeInvalidLength_ThrowsError() async {
        await #expect(throws: SocketError.disconnected) {
            try await WSFrameEncoder.decodeLength(0x7E)
        }
        await #expect(throws: SocketError.disconnected) {
            try await WSFrameEncoder.decodeLength(0x7E, 0x00)
        }
        await #expect(throws: SocketError.disconnected) {
            try await WSFrameEncoder.decodeLength(0x7F, 0xFF, 0xFF, 0xFF)
        }
        await #expect(throws: SocketError.disconnected) {
            try await WSFrameEncoder.decodeLength(0x7F, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00)
        }
        await #expect(throws: WSFrameEncoder.Error.self) {
            try await WSFrameEncoder.decodeLength(0x7F, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00)
        }
        await #expect(throws: WSFrameEncoder.Error.self) {
            try await WSFrameEncoder.decodeLength(0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF)
        }
    }

    @Test
    func decodeMask() async throws {
        #expect(
            try await WSFrameEncoder.decodeMask(0xF0, 0x01, 0x02, 0x03, 0x04) == .init(
                m1: 0x01,
                m2: 0x02,
                m3: 0x03,
                m4: 0x04
            )
        )
        #expect(
            try await WSFrameEncoder.decodeMask(0x70) == nil
        )
        #expect(
            try await WSFrameEncoder.decodeMask(0xFE, 0x00, 0x00, 0x01, 0x02, 0x03, 0x04) == .init(
                m1: 0x01,
                m2: 0x02,
                m3: 0x03,
                m4: 0x04
            )
        )
        #expect(
            try await WSFrameEncoder.decodeMask(0x7E, 0x00, 0x00) == nil
        )
        #expect(
            try await WSFrameEncoder.decodeMask(0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02, 0x03, 0x04) == .init(
                m1: 0x01,
                m2: 0x02,
                m3: 0x03,
                m4: 0x04
            )
        )
        #expect(
            try await WSFrameEncoder.decodeMask(0x7F, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00) == nil
        )
    }

    @Test
    func decodeInvalidMask_ThrowsError() async {
        await #expect(throws: SocketError.disconnected) {
            try await WSFrameEncoder.decodeMask(0xFD, 0x01, 0x02)
        }
        await #expect(throws: SocketError.disconnected) {
            try await WSFrameEncoder.decodeMask(0xFE, 0x00, 0x00, 0x01, 0x02)
        }
        await #expect(throws: SocketError.disconnected) {
            try await WSFrameEncoder.decodeMask(0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02)
        }
    }

    @Test
    func decodePayload() async throws {
        #expect(
            try await WSFrameEncoder.decodePayload(length: 2, mask: nil, 0x01, 0x02, 0x03, 0x04) == Data([0x01, 0x02])
        )
        #expect(
            try await WSFrameEncoder.decodePayload(length: 4, mask: nil, 0x01, 0x02, 0x03, 0x04) == Data([0x01, 0x02, 0x03, 0x04])
        )
        #expect(
            try await WSFrameEncoder.decodePayload(length: 2, mask: (0xFF, 0xFF, 0xFF, 0xFF), 0x00, 0x01, 0x02, 0x03) == Data([0xFF, 0xFE])
        )
        #expect(
            try await WSFrameEncoder.decodePayload(length: 2, mask: nil, 0x01, 0x02, 0x03, 0x04) == Data([0x01, 0x02])
        )
        #expect(
            try await WSFrameEncoder.decodePayload(length: 4, mask: (0xFF, 0xFF, 0xFF, 0xFF), 0x00, 0x01, 0x02, 0x03) == Data([0xFF, 0xFE, 0xFD, 0xFC])
        )
    }

    @Test
    func decodeInvalidPayload_ThrowsError() async {
        await #expect(throws: SocketError.disconnected) {
            try await WSFrameEncoder.decodePayload(length: 10, mask: nil, 0x01, 0x02, 0x03, 0x04)
        }
    }

    // the server can accept the connection and then never answer
    @Test(.deadline(in: .seconds(20)))
    func webSocketConnectionToVI() async throws {
        let addr = try Socket.makeAddressINET(fromIP4: "192.236.209.31", port: 80)
        let socket = try await AsyncSocket.connected(to: addr)

        let key = WebSocketHTTPHandler.makeSecWebSocketKeyValue()

        var request = HTTPRequest.make(path: "/mirror")
        request.headers[.host] = "ws.vi-server.org"
        request.headers[.upgrade] = "websocket"
        request.headers[.connection] = "Upgrade"
        request.headers[.webSocketVersion] = "13"
        request.headers[.webSocketKey] = key

        try await socket.writeRequest(request)
        let response = try await socket.readResponse()

        #expect(
            response.headers[.webSocketAccept] == WebSocketHTTPHandler.makeSecWebSocketAcceptValue(for: key)
        )

        var frame = WSFrame.make(fin: true, opcode: .text, mask: .mock, payload: "FlyingFox".data(using: .utf8)!)
        try await socket.writeFrame(frame)

        frame = WSFrame.make(fin: true, opcode: .text, mask: .mock, payload: "FlyingSox".data(using: .utf8)!)
        try await socket.writeFrame(frame)

        frame = WSFrame.close(mask: .mock)
        try await socket.writeFrame(frame)
        try? await socket.close()
    }

    @Test
    func roundtripLength() async throws {
        for length in 0..<256 {
            let encoded = WSFrameEncoder.encodeLength(length, hasMask: false)
            let decoded = try await WSFrameEncoder.decodeLengthMask(encoded)
            #expect(length == decoded.length)
        }
    }
}

private extension WSFrameEncoder {

    static func decodeFrame(_ bytes: UInt8..., maxPayloadSize: Int = .max) async throws -> WSFrame {
        try await decodeFrame(from: ConsumingAsyncSequence(bytes), maxPayloadSize: maxPayloadSize)
    }

    static func decodeClientFrame(_ bytes: UInt8...) async throws -> WSFrame {
        try await decodeClientFrame(from: ConsumingAsyncSequence(bytes))
    }

    static func decodeLength(_ bytes: UInt8...) async throws -> Int {
        try await decodeLengthMask(bytes).length
    }

    static func decodeMask(_ bytes: UInt8...) async throws -> WSFrame.Mask? {
        try await decodeLengthMask(bytes).mask
    }

    static func decodePayload(length: Int, mask: (UInt8, UInt8, UInt8, UInt8)?, _ bytes: UInt8...) async throws -> Data {
        try await decodePayload(from: ConsumingAsyncSequence(bytes), length: length, mask: mask.map(WSFrame.Mask.init))
    }

    static func decodeLengthMask(_ bytes: [UInt8]) async throws -> (length: Int, mask: WSFrame.Mask?) {
        try await decodeLengthMask(from: ConsumingAsyncSequence(bytes))
    }
}

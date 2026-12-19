//
//  RoutedHTTPHandler.swift
//  FlyingFox
//
//  Created by Simon Whitty on 25/02/2022.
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

public struct RoutedHTTPHandler: HTTPHandler, Sendable {

    private var entries: [Entry] = []

    public init() { }

    public mutating func appendRoute(_ route: HTTPRoute, to handler: some HTTPHandler) {
        append((route, handler))
    }

    public mutating func appendRoute(_ route: HTTPRoute,
                                     handler: @Sendable @escaping @concurrent (HTTPRequest) async throws -> HTTPResponse) {
        append((route, ClosureHTTPHandler(handler)))
    }

    public mutating func appendRoute<each P: HTTPRouteParameterValue>(
        _ route: HTTPRoute,
        handler: @Sendable @escaping @concurrent (HTTPRequest, repeat each P) async throws -> HTTPResponse
    ) {
        let closure = ClosureHTTPHandler { request in
            let params = try route.extractParameterValues(of: (repeat each P).self, from: request)
            return try await handler(request, repeat each params)
        }
        append((route, closure))
    }

    public mutating func appendRoute<each P: HTTPRouteParameterValue>(
        _ route: HTTPRoute,
        handler: @Sendable @escaping @concurrent (repeat each P) async throws -> HTTPResponse
    ) {
        let closure = ClosureHTTPHandler { request in
            let params = try route.extractParameterValues(of: (repeat each P).self, from: request)
            return try await handler(repeat each params)
        }
        append((route, closure))
    }

    public mutating func insertRoute(_ route: HTTPRoute, 
                                     at index: Index,
                                     to handler: some HTTPHandler) {
        insert((route, handler), at: index)
    }

    public mutating func insertRoute(_ route: HTTPRoute,
                                     at index: Index,
                                     handler: @Sendable @escaping @concurrent (HTTPRequest) async throws -> HTTPResponse) {
        insert((route, ClosureHTTPHandler(handler)), at: index)
    }

    public func handleRequest(_ request: HTTPRequest) async throws -> HTTPResponse {
        let matcher = HTTPRouteMatcher(request)
        for entry in entries where entry.route.patternMatch(request: request, nodes: matcher.nodes) {
            guard await entry.route.patternMatch(body: request.bodySequence) else { continue }
            do {
                return try await Self.withMatchedParameters(entry.parameters) {
                    try await entry.handler.handleRequest(request)
                }
            } catch is HTTPUnhandledError {
                continue
            }
        }
        throw HTTPUnhandledError()
    }

    private struct Entry: Sendable {
        var route: HTTPRoute
        var handler: any HTTPHandler
        // made once here, because `HTTPRoute.parameters` makes them each time it's read
        var parameters: [HTTPRoute.Parameter]

        init(_ element: Element) {
            self.route = element.route
            self.handler = element.handler
            self.parameters = element.route.parameters
        }
    }

    private static func withMatchedParameters(
        _ parameters: [HTTPRoute.Parameter],
        operation: () async throws -> HTTPResponse
    ) async throws -> HTTPResponse {
        // Without parameters there is nothing to set, unless this router is inside another
        // whose route has some, which must not be seen by this route's handler.
        if parameters.isEmpty && HTTPRequest.matchedParameters.isEmpty {
            return try await operation()
        }
        return try await HTTPRequest.$matchedParameters.withValue(parameters, operation: operation)
    }
}

public extension RoutedHTTPHandler {
    mutating func appendRoute(
        _ path: String,
        for methods: some Sequence<HTTPMethod>,
        to handler: some HTTPHandler
    ) {
        let route = HTTPRoute(methods: methods, path: path)
        appendRoute(route, to: handler)
    }

    mutating func appendRoute(
        _ path: String,
        for methods: some Sequence<HTTPMethod>,
        handler: @Sendable @escaping @concurrent (HTTPRequest) async throws -> HTTPResponse
    ) {
        let route = HTTPRoute(methods: methods, path: path)
        appendRoute(route, handler: handler)
    }

    mutating func insertRoute(
        _ path: String,
        for methods: some Sequence<HTTPMethod>,
        at index: Index,
        to handler: some HTTPHandler
    ) {
        let route = HTTPRoute(methods: methods, path: path)
        insertRoute(route, at: index, to: handler)
    }

    mutating func insertRoute(
        _ path: String,
        for methods: some Sequence<HTTPMethod>,
        at index: Index,
        handler: @Sendable @escaping @concurrent (HTTPRequest) async throws -> HTTPResponse
    ) {
        let route = HTTPRoute(methods: methods, path: path)
        insertRoute(route, at: index, handler: handler)
    }
}

public extension RoutedHTTPHandler {
    static func handleMatchedRequest(
        _ request: HTTPRequest,
        to route: HTTPRoute,
        handler: (HTTPRequest) async throws -> HTTPResponse
    ) async throws -> HTTPResponse? {
        try await handleMatchedRequest(HTTPRouteMatcher(request), to: route, handler: handler)
    }

    /// Handles the matcher's request when the route matches it, with the route's
    /// parameters available from `HTTPRequest.routeParameters`.
    /// - Returns: the handler's response, or `nil` when the route doesn't match.
    static func handleMatchedRequest(
        _ matcher: HTTPRouteMatcher,
        to route: HTTPRoute,
        handler: (HTTPRequest) async throws -> HTTPResponse
    ) async throws -> HTTPResponse? {
        if await matcher.matches(route) {
            return try await withMatchedParameters(route.parameters) {
                return try await handler(matcher.request)
            }
        }
        return nil
    }
}

extension RoutedHTTPHandler: RangeReplaceableCollection {
    public typealias Index = Array<Element>.Index
    public typealias Element = (route: HTTPRoute, handler: any HTTPHandler)

    public var startIndex: Index { entries.startIndex }
    public var endIndex: Index { entries.endIndex }

    public subscript(index: Index) -> Element {
        get { (entries[index].route, entries[index].handler) }
        set { entries[index] = Entry(newValue) }
    }

    public func index(after i: Index) -> Index {
        entries.index(after: i)
    }

    public mutating func replaceSubrange(_ subrange: Range<Index>, with newElements: some Collection<Element>) {
        entries.replaceSubrange(subrange, with: newElements.map(Entry.init))
    }
}

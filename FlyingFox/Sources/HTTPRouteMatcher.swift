//
//  HTTPRouteMatcher.swift
//  FlyingFox
//
//  Created by Simon Whitty on 19/12/2026.
//  Copyright © 2026 Simon Whitty. All rights reserved.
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


/// Matches routes against one request, splitting its path into components only once.
///
/// `route ~= request` splits the request's path each time, so matching many routes
/// against the same request is quicker with a matcher:
///
/// ```swift
/// let matcher = HTTPRouteMatcher(request)
/// if await matcher.matches(accountRoute) { ... }
/// ```
public struct HTTPRouteMatcher: Sendable {

    public let request: HTTPRequest

    /// The components of the request's path, e.g. `["account", "42"]` for `/account/42`.
    let nodes: [Substring]

    public init(_ request: HTTPRequest) {
        self.request = request
        self.nodes = request.path.split(separator: "/", omittingEmptySubsequences: true)
    }

    /// Whether the route matches the request, as `route ~= request` does.
    public func matches(_ route: HTTPRoute) async -> Bool {
        guard route.patternMatch(request: request, nodes: nodes) else { return false }
        return await route.patternMatch(body: request.bodySequence)
    }

    /// The values of the route's parameters in the request.
    public func parameters(of route: HTTPRoute) -> [HTTPRequest.RouteParameter] {
        route.parameters.extractValues(from: request, nodes: nodes)
    }
}

# AGENTS.md

Notes for coding agents and contributors working in this repository.

## Layout

One Swift package with two library products:

- **FlyingSocks** (`FlyingSocks/Sources`): a cross-platform async socket layer. It has `Socket`, `AsyncSocket` and `SocketPool`, with an event queue per platform: `kQueue` on Darwin, `ePoll` on Linux and Android, and `Poll` elsewhere (Windows).
- **FlyingFox** (`FlyingFox/Sources`): an HTTP server and client built on FlyingSocks, with WebSocket support.

Tests use Swift Testing and live in `FlyingSocks/Tests` and `FlyingFox/Tests`. `CSystemLinux` is a system library target for epoll and eventfd on Linux and Android.

## Supported toolchains

- `swift-tools-version:6.2`, so code must build with Swift 6.2 as well as current releases.
- Don't use syntax or API that needs a newer compiler, such as `withCheckedContinuation` without `isolation:` (Swift 6.4), unless it's wrapped in `#if compiler(>=6.x)`.
- CI (`.github/workflows/build.yml`) builds and tests on:
  - Xcode 27, 26.6 and 26.2
  - Linux Swift 6.2, 6.3 and 6.4, and the Swift 6.5 nightly (allowed to fail until 6.5 is released)
  - Windows Swift 6.4
- CI also builds, but doesn't test:
  - the static Linux SDK (musl)
  - Android with the swift.org 6.4.2 SDK

## Building and testing

```bash
swift build --build-tests
timeout 60 swift test --skip-build
```

Build first, then run the tests with `--skip-build` under a timeout. The whole suite takes about a second, so any run longer than about 10 seconds is a hang. Find the stuck test rather than waiting.

### Linux tests on macOS with `container`

Use Apple's [`container`](https://github.com/apple/container) tool to run the Linux suite from a Mac:

```bash
container run --rm --mount src="$(pwd)",target=/flyingfox,type=bind swift:6.4 \
  bash -c 'cd /flyingfox && swift build --build-tests --scratch-path /tmp/build && timeout 60 swift test --skip-build --scratch-path /tmp/build'
```

- `--scratch-path /tmp/build` keeps Linux build products out of the shared `.build` directory used by macOS builds.
- Leave out `-it` when there's no terminal, for example when an agent or script runs it. `container run -it` fails without a TTY.
- `./container-run-tests.sh` runs the same suite interactively (with `-it`) on `swift:6.4`.
- Swap the image tag (`swift:6.2`, `swift:6.3` …) to test another toolchain. The first pull of an image takes a minute or two.

### Finding a hanging test

- `swift test` buffers its console output, so when a hung run is killed, the last results you see aren't reliable.
- Pass `--event-stream-output-path <file> --experimental-event-stream-version 0` to get a JSON line per event. While the run is still going, SwiftPM writes these to a temporary `event-stream-*.jsonl` file (find it with `lsof -p <pid>` on the `swiftpm-testing-helper` process). It only copies the file to your path at the end.
- A test with a `testStarted` event and no `testEnded` is the stuck one.
- `sample <pid>` on macOS shows where each thread is waiting.
- On macOS, `timeout` kills `swift test` but leaves its `swiftpm-testing-helper` child running, still holding sockets and CPU. Kill any leftover helper (`pkill -f swiftpm-testing-helper`) before the next run, or it can make later runs slow or flaky.

### Known flaky tests

- `WSFrameEncoderTests.webSocketConnectionToVI` connects to an external server (ws.vi-server.org) and can fail without network access.

If it fails, run it on `main` before blaming your change.

## Concurrency primitives

### `NonisolatedNonsendingByDefault`

The package enables this upcoming feature, so a nonisolated `async` function runs on its caller's actor unless it's marked `@concurrent`.

- **Mark public handler closure types `@concurrent`**, as `appendRoute` and `ClosureHTTPHandler` do. Without it, the Swift 6.4 compiler crashes compiling a client's synchronous closure passed to a parameter-pack `appendRoute`, even when the client doesn't enable the feature. It also keeps handlers off the caller's actor, as before.
- **Calling the standard library's `next()` on a generic `AsyncIterator`** from a nonsending function fails with "sending risks causing data races". Mark the calling function `@concurrent`. `next(isolation:)` would avoid that, but it needs macOS 15.
- **Keep the `isolation:` parameter of `withIdentifiableContinuation`.** Before Swift 6.4, `#isolation` inside it doesn't reach the body, which then runs off the caller's actor. `IdentifiableContinuationTests` catches this on Linux 6.2 and 6.3, not on macOS.

### `Mutex`

`FlyingSocks/Sources/Mutex.swift`:

- **Darwin:** a backport, because `Synchronization.Mutex` needs macOS 15, iOS 18, tvOS 18, watchOS 11 and visionOS 2.
- **Everywhere else:** `Mutex` is a typealias for `Synchronization.Mutex`.

What this means in practice:

- Store a `Mutex` in a `let`. `Synchronization.Mutex` can't be a `var`.
- Only `withLock` and `copy()` are available on every platform. Don't add API that only the backport has.
- Every file that uses `Mutex` must import `Synchronization` off Darwin, because `MemberImportVisibility` hides `withLock` and `init` otherwise. macOS builds don't catch a missing import; only Linux and Windows do:

  ```swift
  #if !canImport(Darwin)
  import Synchronization
  #endif
  ```

### `Disconnected`

`FlyingSocks/Sources/Disconnected.swift` mirrors the `Disconnected` type from [SE-0538](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0538-disconnected.md), which arrives in the Synchronization module with Swift 6.5. Replace it with the standard library type once the minimum supported Swift version includes it.

- Use it to store a non-`Sendable` value, for example in an actor, so it can later be taken out and sent across an isolation boundary.
- Values only go in and out through `sending`, so the compiler checks the value really is disconnected. Prefer it to unchecked `@unchecked Sendable` boxes.
- It's `~Copyable`, so it can't be a `Task`'s result type. `withDeadline` uses a private `UncheckedSendable` box for that one case.

### `withDeadline`

`FlyingSocks/Sources/withDeadline.swift` has `withDeadline(in: TimeInterval)`, the package's one entry point for [SE-0526](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0526-deadline.md)'s `withDeadline`. Use it for any time limit.

- **Don't forward it to the standard library's on Swift 6.5.** That one starts a timer, and waits for it to finish, even when the body never suspends, as many HTTP handlers don't. Benchmark both before switching.
- **Don't add `Clock` or `Duration` forms.** They'd be ambiguous with the standard library's on Swift 6.5. The `TimeInterval` parameter never matches them.

- **No timeout error.** When the deadline expires, the body is cancelled, and `withDeadline` returns or throws whatever the body does, usually `CancellationError`.
- **Reporting `SocketError.timeout` is the caller's job.** Where public API promises it, the caller maps `CancellationError` itself:

  ```swift
  do {
      return try await withDeadline(in: timeout) { ... }
  } catch is CancellationError where !Task.isCancelled {
      throw SocketError.makeTaskTimeout(seconds: timeout)
  }
  ```

  `AsyncSocket.connected(to:timeout:)` and `HTTPServer.waitUntilListening(timeout:)` do this.
- **Don't rely on the deadline to stop a body that never suspends.** The body starts immediately on the caller's thread. The timeout only starts, and the caller's cancellation only arrives, once it first suspends.
- **It differs from the proposal so it builds with the package's deployment targets:**
  - the body runs in a child task that inherits the caller's isolation (`isolation: isolated (any Actor)? = #isolation` stands in for `nonisolated(nonsending)`)
  - untyped `throws`, and a Copyable `Return`

## Parsing bytes

`FlyingFox/Sources/ASCII.swift` has `ASCIIBytes`, a cursor over a `Span<UInt8>` that reads HTTP head lines in place. Use it for any new parsing of message bytes, with its `CharacterSet`s for the RFC character classes.

- **It's `~Copyable` and `~Escapable`**, which needs the experimental `Lifetimes` feature enabled in `Package.swift`.
- **Annotate every method that changes `self`:**
  - `@_lifetime(copy self)` when it returns an `ASCIIBytes`,
  - `@_lifetime(self: copy self)` when it doesn't. Swift 6.2 requires this one; later compilers infer it, so only a Swift 6.2 build catches a missing one.
- **Take `.span` from an `ArraySlice` held in a variable or parameter.** A span of a temporary, such as `array[...].span`, doesn't compile, and `Array.span` needs macOS 26.
- **In tests, read plain values out before `#expect`.** The macro can't take an expression that uses an `ASCIIBytes`:

  ```swift
  let count = bytes.count
  #expect(count == 2)
  ```

## Encoding responses

`HTTPEncoder.encodeResponseHead` writes a response head, and a small body after it, as bytes through an `OutputSpan<UInt8>` into a buffer each `HTTPConnection` keeps and reuses.

- **Count every byte before writing it.** An `OutputSpan` can't grow, and appending past its capacity traps. A change to what the encoder writes must change its `capacity` to match.
- **Take the buffer out of `OutputBuffer` to change it, and put it back after.** Its lock is never held while a response is sent.

## Reading requests

`AsyncBufferingSequence` reads a connection's bytes. A read that finds nothing can yield and read again before it waits in the pool, and `defaultReadAgains` says how many times on each platform.

- **Measure on a platform before changing its count.** Reading again is faster on Linux and slower on macOS, so a result from one says nothing about the other.
- **Pass `readAgains:` in a test that depends on how many reads come before a wait**, so it runs the same on every platform.

## Socket pools and event queues

`SocketPool` is a `final class` that guards its event queue and a `SlotTable` of waiting tasks with one `Mutex`. It runs `EventQueue.getNotifications()` (a blocking `kevent` or `epoll_wait`) on its own serial `DispatchQueue`, using a copy of the queue struct.

- **Never resume a task while holding the pool's lock.** Take its `Slot` out of the table under the lock and resume it once the lock is released. Cancelling a task holds its status lock while the handler in `suspendSocket` waits for the pool's lock, and resuming that task needs its status lock.
- **Never close a socket while holding the pool's lock.** `closeSocket(_:)` takes the socket's waiters and forgets the socket under the lock, then closes the descriptor. The queue's thread may have just copied the socket to wait on, and `WSAPoll` fails when it starts with no valid socket, which ends the pool.
- **A socket has one slot to read and one to write.** A second wait for an event that a task is already waiting for throws. A task waiting for both events takes the read slot.
- **Decide whether a wait may start under the lock that adds it.** `suspendSocket` checks the pool's state, the task's cancellation and the socket's removed mark in the same `withLock` that adds the waiter, so a cancel or `removeSocket(_:)` that came first isn't missed.
- **A one-shot queue (`isOneShot`) stops notifying an event once it has notified it.** The kqueue and epoll pools are one-shot.
  - Add a socket's events again for every wait, together with the events other tasks still wait for: epoll disarms the whole socket.
  - Leave the events of a cancelled wait with the queue. Its notification finds nobody waiting.
- **For a queue that isn't one-shot, remove each task's events exactly as they were added.** `Poll` keeps an entry for each set of events, and an entry left behind is polled for good.
- **`stop()`** must wake a pending or in-progress wait without closing anything. `ePoll` writes to an eventfd canary.
- **`close()`** releases the descriptors, once no wait can still be using them.
- **Never close a descriptor that another thread may be about to use.** The kernel reuses descriptor numbers at once, so a stale `kevent` or `epoll_wait` call would then act on another queue or socket. This has caused hangs before.
- **A socket closed while registered leaves kqueue or epoll silently, without an event.** `AsyncSocket.close()` calls the pool's `closeSocket(_:)`, which wakes anything suspended on the socket before it closes the descriptor.
- **To stop a task that is using a socket, call the pool's `removeSocket(_:)` and let that task close the socket.** The task's wait fails with `SocketError.disconnected`, now or when it next waits. `HTTPServer.stop()` does this for the listening socket.
- **Close a socket that was removed from a pool with `AsyncSocket.close()` or `closeSocket(_:)`**, not `Socket.close()`. The pool refuses waits for a removed descriptor until one of them closes it, or the pool is prepared again.
- **In tests, close a descriptor once.** Tests run in parallel in one process, so a second `close()` can close a socket another test was just given.

## Conventions

- Source files start with the MIT licence header used across the repository.
- Use `package` access for API shared between FlyingSocks and FlyingFox that isn't meant to be public.
- Comments that implement HTTP or WebSocket behaviour cite the RFC section, for example `RFC 9112 §6.3`.
- Keep pull requests to one concern. Unrelated fixes, such as CI changes or a bug found along the way, go in their own PR.

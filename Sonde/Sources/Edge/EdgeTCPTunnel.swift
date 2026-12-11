import Foundation
import NIO
import os

/// Local `127.0.0.1:<localPort>` NIO TCP server that bridges every accepted socket
/// directly through `SondeEdgeClient`'s `/v1/tcp-tunnel?port=<remotePort>` WebSocket stream.
final class EdgeLocalPortTunnel: @unchecked Sendable {
    let remotePort: Int
    let localPort: Int
    private let serverChannel: Channel
    private let closedFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let activeChildren = OSAllocatedUnfairLock<[ObjectIdentifier: (Channel, URLSessionWebSocketTask)]>(initialState: [:])

    private init(remotePort: Int, localPort: Int, serverChannel: Channel) {
        self.remotePort = remotePort
        self.localPort = localPort
        self.serverChannel = serverChannel
    }

    var isActive: Bool {
        !closedFlag.withLock { $0 } && serverChannel.isActive
    }

    static func start(over edgeClient: SondeEdgeClient, remotePort: Int) async throws -> EdgeLocalPortTunnel {
        let group = MultiThreadedEventLoopGroup.singleton
        let tunnelBox = OSAllocatedUnfairLock<EdgeLocalPortTunnel?>(initialState: nil)

        let serverChannel = try await ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { localChannel in
                do {
                    let wsTask = try edgeClient.makeTunnelWebSocket(remotePort: remotePort)
                    let bridge = WSBridgeHandler(wsTask: wsTask)
                    return localChannel.pipeline.addHandler(bridge).map {
                        let tunnel = tunnelBox.withLock { $0 }
                        let id = ObjectIdentifier(localChannel)
                        let accepted = tunnel?.closedFlag.withLock { !$0 } ?? true
                        guard accepted else {
                            wsTask.cancel(with: .goingAway, reason: nil)
                            localChannel.close(promise: nil)
                            return
                        }
                        tunnel?.activeChildren.withLock { $0[id] = (localChannel, wsTask) }
                        localChannel.closeFuture.whenComplete { _ in
                            tunnel?.activeChildren.withLock { _ = $0.removeValue(forKey: id) }
                            wsTask.cancel(with: .normalClosure, reason: nil)
                        }
                        // Pump WS binary frames -> local TCP channel
                        Task.detached(priority: .userInitiated) {
                            while localChannel.isActive {
                                do {
                                    let msg = try await wsTask.receive()
                                    let data: Data
                                    switch msg {
                                    case .data(let d): data = d
                                    case .string(let s): data = Data(s.utf8)
                                    @unknown default: continue
                                    }
                                    if !data.isEmpty {
                                        var buf = localChannel.allocator.buffer(capacity: data.count)
                                        buf.writeBytes(data)
                                        localChannel.writeAndFlush(buf, promise: nil)
                                    }
                                } catch {
                                    localChannel.close(promise: nil)
                                    break
                                }
                            }
                        }
                    }
                } catch {
                    return localChannel.eventLoop.makeFailedFuture(error)
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()

        guard let boundPort = serverChannel.localAddress?.port else {
            try? await serverChannel.close()
            throw LocalPortForwardError.bindFailed
        }

        let tunnel = EdgeLocalPortTunnel(remotePort: remotePort, localPort: boundPort, serverChannel: serverChannel)
        tunnelBox.withLock { $0 = tunnel }
        return tunnel
    }

    func close() async {
        closedFlag.withLock { $0 = true }
        let items = activeChildren.withLock { map -> [(Channel, URLSessionWebSocketTask)] in
            let list = Array(map.values)
            map.removeAll()
            return list
        }
        for (ch, ws) in items {
            ws.cancel(with: .normalClosure, reason: nil)
            ch.close(promise: nil)
        }
        try? await serverChannel.close()
    }
}

private final class WSBridgeHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    private let wsTask: URLSessionWebSocketTask

    init(wsTask: URLSessionWebSocketTask) {
        self.wsTask = wsTask
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buf = unwrapInboundIn(data)
        let bytes = Data(buf.readableBytesView)
        guard !bytes.isEmpty else { return }
        let channel = context.channel
        Task {
            do {
                try await wsTask.send(.data(bytes))
            } catch {
                channel.close(promise: nil)
            }
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        wsTask.cancel(with: .normalClosure, reason: nil)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        wsTask.cancel(with: .goingAway, reason: nil)
        context.close(promise: nil)
    }
}

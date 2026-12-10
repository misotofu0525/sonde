@preconcurrency import Citadel
import Foundation
import NIO
@preconcurrency import NIOSSH
import os

/// Bidirectional NIO bridge between a local loopback socket and a remote DirectTCPIP SSH channel.
private final class BidirectionalBridgeHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private static let maxPendingBytes = 2 * 1024 * 1024

    private var partner: Channel?
    private var pendingReads: [ByteBuffer] = []
    private var pendingBytes = 0
    private var context: ChannelHandlerContext?
    private var isInactive = false

    func attach(partner: Channel) {
        if isInactive || !(context?.channel.isActive ?? false) {
            partner.close(promise: nil)
            return
        }
        self.partner = partner
        guard let ctx = context else { return }
        if !pendingReads.isEmpty {
            let queued = pendingReads
            pendingReads.removeAll()
            pendingBytes = 0
            for buf in queued {
                partner.write(buf, promise: nil)
            }
            partner.flush()
        }
        ctx.read()
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        if let partner {
            partner.writeAndFlush(buffer, promise: nil)
        } else {
            pendingBytes += buffer.readableBytes
            if pendingBytes > Self.maxPendingBytes {
                pendingReads.removeAll()
                pendingBytes = 0
                context.close(promise: nil)
                return
            }
            pendingReads.append(buffer)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        isInactive = true
        partner?.close(promise: nil)
        partner = nil
        pendingReads.removeAll()
        pendingBytes = 0
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        isInactive = true
        partner?.close(promise: nil)
        partner = nil
        pendingReads.removeAll()
        pendingBytes = 0
        context.close(promise: nil)
    }
}

/// Manages an ephemeral local TCP listener on `127.0.0.1:<localPort>` that forwards
/// every accepted connection through an existing Citadel `SSHClient` to `127.0.0.1:<remotePort>`.
final class LocalPortForwardTunnel: @unchecked Sendable {
    let remoteHost: String
    let remotePort: Int
    let localPort: Int
    private let serverChannel: Channel
    private let activeChildren = OSAllocatedUnfairLock<[ObjectIdentifier: Channel]>(initialState: [:])
    private let closedFlag = OSAllocatedUnfairLock<Bool>(initialState: false)

    private init(
        remoteHost: String,
        remotePort: Int,
        localPort: Int,
        serverChannel: Channel
    ) {
        self.remoteHost = remoteHost
        self.remotePort = remotePort
        self.localPort = localPort
        self.serverChannel = serverChannel
    }

    var isActive: Bool {
        !closedFlag.withLock { $0 } && serverChannel.isActive
    }

    private func registerChild(_ channel: Channel) -> Bool {
        let id = ObjectIdentifier(channel)
        let accepted = closedFlag.withLock { isClosed -> Bool in
            guard !isClosed else { return false }
            activeChildren.withLock { $0[id] = channel }
            return true
        }
        if !accepted {
            channel.close(promise: nil)
            return false
        }
        channel.closeFuture.whenComplete { [weak self] _ in
            self?.activeChildren.withLock { _ = $0.removeValue(forKey: id) }
        }
        return true
    }

    static func start(
        over sshClient: SSHClient,
        remoteHost: String = "127.0.0.1",
        remotePort: Int
    ) async throws -> LocalPortForwardTunnel {
        let group = MultiThreadedEventLoopGroup.singleton
        let tunnelBox = OSAllocatedUnfairLock<LocalPortForwardTunnel?>(initialState: nil)

        let serverChannel = try await ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { localChannel in
                let localBridge = BidirectionalBridgeHandler()
                return localChannel.pipeline.addHandler(localBridge).map {
                    let tunnel = tunnelBox.withLock { $0 }
                    if let tunnel, !tunnel.registerChild(localChannel) {
                        return
                    }
                    let remoteOrigin = (try? SocketAddress(ipAddress: "127.0.0.1", port: 0))
                        ?? (try! SocketAddress(ipAddress: "127.0.0.1", port: 0))
                    let directSettings = SSHChannelType.DirectTCPIP(
                        targetHost: remoteHost,
                        targetPort: remotePort,
                        originatorAddress: remoteOrigin
                    )
                    Task {
                        guard localChannel.isActive else { return }
                        do {
                            let remoteBridge = BidirectionalBridgeHandler()
                            let remoteChannel = try await sshClient.createDirectTCPIPChannel(using: directSettings) { sshChannel in
                                sshChannel.pipeline.addHandler(remoteBridge)
                            }
                            if let tunnel, !tunnel.registerChild(remoteChannel) {
                                localChannel.close(promise: nil)
                                return
                            }
                            guard localChannel.isActive else {
                                remoteChannel.close(promise: nil)
                                return
                            }
                            remoteChannel.eventLoop.execute {
                                remoteBridge.attach(partner: localChannel)
                            }
                            localChannel.eventLoop.execute {
                                localBridge.attach(partner: remoteChannel)
                            }
                        } catch {
                            localChannel.close(promise: nil)
                        }
                    }
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()

        guard let boundPort = serverChannel.localAddress?.port else {
            try? await serverChannel.close()
            throw LocalPortForwardError.bindFailed
        }

        let tunnel = LocalPortForwardTunnel(
            remoteHost: remoteHost,
            remotePort: remotePort,
            localPort: boundPort,
            serverChannel: serverChannel
        )
        tunnelBox.withLock { $0 = tunnel }
        return tunnel
    }

    func close() async {
        closedFlag.withLock { $0 = true }
        let children = activeChildren.withLock { map -> [Channel] in
            let list = Array(map.values)
            map.removeAll()
            return list
        }
        for child in children {
            child.close(promise: nil)
        }
        try? await serverChannel.close()
    }
}

enum LocalPortForwardError: Error, LocalizedError {
    case bindFailed

    var errorDescription: String? {
        "无法在本地 127.0.0.1 绑定转发端口"
    }
}

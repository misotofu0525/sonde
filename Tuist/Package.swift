// swift-tools-version: 6.0
import PackageDescription

// External Swift packages are integrated natively via Xcode SwiftPM in Project.swift
// to preserve SwiftTerm's Metal shader compilation and build tool plugins cleanly.
let package = Package(
    name: "CollieDependencies",
    dependencies: []
)

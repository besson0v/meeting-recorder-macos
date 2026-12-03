// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeetingRecorder",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "MeetingRecorder", targets: ["MeetingRecorder"])],
    targets: [
        .executableTarget(
            name: "MeetingRecorder",
            path: "Sources"
        )
    ]
)

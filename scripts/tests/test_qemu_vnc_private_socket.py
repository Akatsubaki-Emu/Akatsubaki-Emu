from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]


def source(path: str) -> str:
    return (ROOT / path).read_text(encoding="utf-8")


class QEMUVNCPrivateSocketTests(unittest.TestCase):
    def test_builder_uses_private_unix_socket(self):
        builder = source("src/QEMU/QEMUCommandBuilder.swift")
        self.assertIn(
            'static let vncSocketPath = FileManager.default.temporaryDirectory.appendingPathComponent("v.sock").path',
            builder,
        )
        self.assertIn('"unix:\\(Self.vncSocketPath)"', builder)
        self.assertNotIn("127.0.0.1:0", builder)

    def test_vnc_client_uses_network_unix_endpoint(self):
        client = source("src/QEMU/QEMUVNCClient.swift")
        self.assertIn(
            "func start(socketPath: String = QEMUCommandBuilder.vncSocketPath)",
            client,
        )
        self.assertIn(
            "NWConnection(to: .unix(path: normalizedSocketPath), using: .tcp)",
            client,
        )
        self.assertIn("socketURL.path.utf8.count < 104", client)
        self.assertIn(
            "socketURL.deletingLastPathComponent().standardizedFileURL.path == temporaryDirectory.path",
            client,
        )
        self.assertNotIn('NWConnection(host: "127.0.0.1"', client)

    def test_runtime_cleans_and_checks_both_sockets(self):
        runtime = source("src/QEMU/QEMUNativeRuntime.swift")
        self.assertIn("QEMUCommandBuilder.qmpSocketPath.utf8.count < 104,", runtime)
        self.assertIn("QEMUCommandBuilder.vncSocketPath.utf8.count < 104 else", runtime)
        self.assertGreaterEqual(
            runtime.count("removeItem(atPath: QEMUCommandBuilder.vncSocketPath)"),
            2,
        )

    def test_docs_describe_private_socket(self):
        docs = source("docs/QEMU_BUILD_WORKFLOW.md")
        architecture = source("docs/HYBRID_RUNTIME_ARCHITECTURE.md")
        self.assertIn("v.sock", docs)
        self.assertIn("v.sock", architecture)
        self.assertIn("private Unix-domain VNC client", docs)
        self.assertNotIn("127.0.0.1", docs)


if __name__ == "__main__":
    unittest.main()

//
//  main.swift
//  torrentkit-cli
//
//  A thin command-line front-end over `TorrentKit.Session` for manual testing,
//  CI smoke tests, and the loopback self-test — independent of the QBTSwift app.
//  Uses only the public `Session` API and hand-rolled argument parsing (the
//  package stays dependency-free).
//

import Foundation

func printUsage() {
    Output.line(
        """
        torrentkit-cli — a pure-Swift BitTorrent driver

        USAGE:
          torrentkit-cli selftest [--root <dir>] [--timeout <s>]
          torrentkit-cli download <magnet|file.torrent> [--save <dir>] [--timeout <s>] [--no-dht]
          torrentkit-cli seed <path> [--tracker <url>]
          torrentkit-cli create <path> [--out <file>] [--tracker <url>]

        COMMANDS:
          selftest   Offline loopback create→seed→download→verify; exits 0 on byte-verified success.
          download   Download a magnet or .torrent, printing a live status line until complete/timeout.
          seed       Create a torrent from a path and seed it, printing the magnet.
          create     Write a .torrent for a file or directory.
        """
    )
}

let arguments = Array(CommandLine.arguments.dropFirst())

guard let subcommand = arguments.first else {
    printUsage()
    exit(2)
}

let rest = Array(arguments.dropFirst())
let exitCode: Int32

switch subcommand {
case "selftest":
    exitCode = await Commands.selftest(rest)
case "download":
    exitCode = await Commands.download(rest)
case "seed":
    exitCode = await Commands.seed(rest)
case "create":
    exitCode = await Commands.create(rest)
case "-h", "--help", "help":
    printUsage()
    exitCode = 0
default:
    Output.note("Unknown command: \(subcommand)")
    printUsage()
    exitCode = 2
}

exit(exitCode)

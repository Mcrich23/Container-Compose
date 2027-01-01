//
//  main.swift
//  Container-Compose
//
//  Created by Morris Richman on 6/18/25.
//

import ContainerComposeCore
import Foundation

@main
struct Application {
    static func main() async {
        if let warning = Main.startupWarning(arguments: Array(CommandLine.arguments.dropFirst())) {
            FileHandle.standardError.write(Data("\(warning)\n".utf8))
        }
        await Main.main()
    }
}

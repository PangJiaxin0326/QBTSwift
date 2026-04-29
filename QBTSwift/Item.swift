//
//  Item.swift
//  QBTSwift
//
//  Created by Jiaxin Pang on 2026/4/29.
//

import Foundation
import SwiftData

@Model
final class Item {
    var timestamp: Date
    
    init(timestamp: Date) {
        self.timestamp = timestamp
    }
}

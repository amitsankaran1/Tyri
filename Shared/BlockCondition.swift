//
//  BlockCondition.swift
//  Tyri
//
//  Extensible multivariable condition model for Model 2 (Start / End triggers).
//  Compiled into BOTH Tyri and TyriMonitor via the synchronized Shared/ folder.
//

import Foundation

enum ConditionCombinator: String, Codable, Equatable, Hashable {
    case all // AND
    case any // OR ("whichever comes first")
}

enum LocationTrigger: String, Codable, Equatable, Hashable {
    case inside   // Presence guard: currently inside place
    case outside  // Presence guard: currently outside place
    case onExit   // Transition trigger: left place (.inside -> .outside)
    case onEnter  // Transition trigger: entered place (.outside -> .inside)
}

enum BlockCondition: Codable, Equatable, Hashable {
    case location(placeID: UUID, trigger: LocationTrigger)

    var placeID: UUID? {
        switch self {
        case .location(let placeID, _): return placeID
        }
    }

    var locationTrigger: LocationTrigger? {
        switch self {
        case .location(_, let trigger): return trigger
        }
    }
}

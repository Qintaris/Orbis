//
//  KickbacksPresentationPolicy.swift
//  boringNotch
//
//  Deterministic display policy for the mirrored Kickbacks creative.
//

import Foundation

struct KickbacksPresentationPolicy {
    private(set) var hasActiveWork = false

    mutating func setHasActiveWork(_ isActive: Bool, at _: Date) {
        hasActiveWork = isActive
    }

    func shouldPresentCreative(hasCreative: Bool, at _: Date) -> Bool {
        hasActiveWork && hasCreative
    }
}

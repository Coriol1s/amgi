//
//  BodyMapLayout.swift
//  PlanFeature
//
//  Where each cut-out in BodyMap.xcassets sits on the body, as fractions of
//  the body's width and height. Generated along with the images.
//

import AppCore
import CoreGraphics

enum BodyMapLayout {
    /// The body's width over its height.
    static let aspect: CGFloat = 0.7891

    static let boxes: [BodySystem: CGRect] = [
        .rheumatology: CGRect(x: 0.0342, y: 0.0232, width: 0.9315, height: 0.9768),
        .hematology: CGRect(x: 0.0660, y: 0.0431, width: 0.8680, height: 0.9569),
        .neurology: CGRect(x: 0.4099, y: 0.0296, width: 0.1793, height: 0.6244),
        .pulmonology: CGRect(x: 0.3219, y: 0.2514, width: 0.3562, height: 0.3068),
        .infectious: CGRect(x: 0.4654, y: 0.3415, width: 0.2021, height: 0.2810),
        .gastroenterology: CGRect(x: 0.3488, y: 0.5035, width: 0.3024, height: 0.3749),
        .hepatology: CGRect(x: 0.3366, y: 0.5151, width: 0.2461, height: 0.1350),
        .nephrology: CGRect(x: 0.3553, y: 0.5775, width: 0.2893, height: 0.3299),
        .endocrinology: CGRect(x: 0.4352, y: 0.2553, width: 0.1907, height: 0.4212),
        .cardiology: CGRect(x: 0.4344, y: 0.3550, width: 0.1638, height: 0.1749),
        .ecg: CGRect(x: 0.2700, y: 0.3350, width: 0.4600, height: 0.1150),
    ]
}

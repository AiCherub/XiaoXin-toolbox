// Generated from docs/data/dolby-tuning-17AA38AB.json (the Windows Dolby DAX3 tuning for
// this laptop's speakers, DEV_0287_SUBSYS_17AA38AB). Values in dB.

enum DolbyTuning {
    static let bandHz: [Float] = [47, 141, 234, 328, 469, 656, 844, 1031, 1313, 1688, 2250, 3000, 3750, 4688, 5813, 7125, 9000, 11250, 13875, 19688]

    /// Dynamic mode's extra EQ. On Windows, Dynamic turns on Dolby's adaptive "Intelligent EQ"
    /// (ieq_balanced target, amount 10); the other modes don't. The real thing adapts to the
    /// content; this is a fixed, gentle stand-in: the shape of the ieq_balanced target
    /// (relative to its 141 Hz–5.8 kHz average) at 30%, limited to ±3 dB.
    static let dynamicIEQ: [Float] = [-0.75, -0.5, 0.5, 0.5, 0.25, 0, 0, 0, 0.25, 0.25, 0.5, 0.25, 0, -0.75, -1, -1.75, -2.25, -3, -3, -3]

    struct Profile {
        let eqLeft: [Float]
        let eqRight: [Float]
        let boostDB: Float
        let bassLimitDB: Float
        let leveler: Float
        let dialog: Float
    }

    static let profiles: [SpeakerProfile: Profile] = [
        .dynamic: Profile(eqLeft: [0, 3, 2, 1, -2, 0, 0, -1, 2, 1, 0, 2.5, 4, 4, 4.5, 5.5, 5.5, 5.5, 4, -2],
                         eqRight: [0, 3, 2, 1, -2, 0, 0, -1, 2, 1, 0, 2.5, 4, 4, 4.5, 5.5, 5.5, 5.5, 4, -2],
                         boostDB: 4, bassLimitDB: -5.03, leveler: 3, dialog: 5),
        .movie: Profile(eqLeft: [0, 3, 2, 1, -2, 0, 0, -1, 2, 1, 0, 2.5, 4, 4, 4.5, 5.5, 5.5, 5.5, 4, -2],
                         eqRight: [0, 3, 2, 1, -2, 0, 0, -1, 2, 1, 0, 2.5, 4, 4, 4.5, 5.5, 5.5, 5.5, 4, -2],
                         boostDB: 4, bassLimitDB: -5.03, leveler: 3, dialog: 5),
        .music: Profile(eqLeft: [0, 3, 2, 1, -2, 0, 0, -1, 2, 1, 0, 2.5, 4, 4, 4.5, 5.5, 5.5, 5.5, 4, -2],
                         eqRight: [0, 3, 2, 1, -2, 0, 0, -1, 2, 1, 0, 2.5, 4, 4, 4.5, 5.5, 5.5, 5.5, 4, -2],
                         boostDB: 6, bassLimitDB: -5.03, leveler: 0, dialog: 0),
        .game: Profile(eqLeft: [0, 3, 2, 1, -2, 0, 0, -1, 2, 1, 0, 2.5, 4, 4, 4.5, 5.5, 5.5, 5.5, 4, -2],
                         eqRight: [0, 3, 2, 1, -2, 0, 0, -1, 2, 1, 0, 2.5, 4, 4, 4.5, 5.5, 5.5, 5.5, 4, -2],
                         boostDB: 4, bassLimitDB: -5.03, leveler: 0, dialog: 0),
        .voice: Profile(eqLeft: [0, 0, 0, 0, -1.75, 1.125, 1.625, -0.875, 1.875, 0.875, 0, 2.625, 3.75, 4.25, 4.5, 5.25, 5.5, 5.25, 4.125, -2],
                         eqRight: [0, 0, 0, 0, -1.75, 1.125, 1.625, -0.875, 1.875, 0.875, 0, 2.625, 3.75, 4.25, 4.5, 5.25, 5.5, 5.25, 4.125, -2],
                         boostDB: 6, bassLimitDB: -5.03, leveler: 0, dialog: 3),
    ]
}

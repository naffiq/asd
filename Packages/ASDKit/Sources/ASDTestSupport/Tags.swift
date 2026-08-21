import Testing

extension Tag {
    /// Touches a real binary on the machine (`git`, `tmux`, `claude`, `/bin/sh`).
    ///
    /// These are what keep the fakes honest: everything else asserts on argv we *believe* is
    /// right, and only these prove the belief. Slower and machine-dependent, hence the tag:
    ///
    ///     swift test --filter-tag contract       # only the contract tier
    ///     swift test --skip-tag contract         # hermetic tests only
    @Tag public static var contract: Tag
}

/// A management profile is distinct from provisioning mode and reachability.
enum ManagementProfile {
  amt('Intel AMT'),
  standard('Standard Manageability'),
  unknown('Profile unknown');

  const ManagementProfile(this.label);
  final String label;
}

/// Unknown features remain usable. Only positive evidence blocks a control.
enum Availability { enabled, disabled, unsupported, unknown }

class DeviceCapabilities {
  const DeviceCapabilities({
    this.profile = ManagementProfile.unknown,
    this.kvmState = Availability.unknown,
    this.serial = Availability.unknown,
    this.media = Availability.unknown,
  });

  final ManagementProfile profile;
  final Availability kvmState, serial, media;

  Availability get kvm => profile == ManagementProfile.standard
      ? Availability.unsupported
      : kvmState;
}

extension AvailabilityPolicy on Availability {
  bool get blocked =>
      this == Availability.unsupported || this == Availability.disabled;
}

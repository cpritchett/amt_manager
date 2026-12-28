/// Credential model — stores AMT device login credentials
library;

class AmtCredential {
  final String deviceId;
  final String username;
  final String passwordEncrypted;
  final String? certPemEncrypted;
  final DateTime createdAt;
  final DateTime updatedAt;

  const AmtCredential({
    required this.deviceId,
    required this.username,
    required this.passwordEncrypted,
    this.certPemEncrypted,
    required this.createdAt,
    required this.updatedAt,
  });

  factory AmtCredential.fromJson(Map<String, dynamic> json) {
    return AmtCredential(
      deviceId: json['deviceId'] as String,
      username: json['username'] as String,
      passwordEncrypted: json['passwordEncrypted'] as String,
      certPemEncrypted: json['certPemEncrypted'] as String?,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'deviceId': deviceId,
      'username': username,
      'passwordEncrypted': passwordEncrypted,
      'certPemEncrypted': certPemEncrypted,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  AmtCredential copyWith({
    String? deviceId,
    String? username,
    String? passwordEncrypted,
    String? certPemEncrypted,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return AmtCredential(
      deviceId: deviceId ?? this.deviceId,
      username: username ?? this.username,
      passwordEncrypted: passwordEncrypted ?? this.passwordEncrypted,
      certPemEncrypted: certPemEncrypted ?? this.certPemEncrypted,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

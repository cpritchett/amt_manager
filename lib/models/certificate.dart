/// Certificate model — represents an AMT device certificate
library;

class AmtCertificate {
  final String subject;
  final String issuer;
  final DateTime notBefore;
  final DateTime notAfter;
  final String fingerprintSha256;
  final bool isTrusted;
  final String type; // "device", "user", "application"

  const AmtCertificate({
    required this.subject,
    required this.issuer,
    required this.notBefore,
    required this.notAfter,
    required this.fingerprintSha256,
    this.isTrusted = false,
    this.type = 'device',
  });

  bool get isExpired => DateTime.now().isAfter(notAfter);
  bool get isExpiringSoon =>
      !isExpired && notBefore.difference(DateTime.now()).inDays < 30;

  AmtCertificate copyWith({
    String? subject,
    String? issuer,
    DateTime? notBefore,
    DateTime? notAfter,
    String? fingerprintSha256,
    bool? isTrusted,
    String? type,
  }) {
    return AmtCertificate(
      subject: subject ?? this.subject,
      issuer: issuer ?? this.issuer,
      notBefore: notBefore ?? this.notBefore,
      notAfter: notAfter ?? this.notAfter,
      fingerprintSha256: fingerprintSha256 ?? this.fingerprintSha256,
      isTrusted: isTrusted ?? this.isTrusted,
      type: type ?? this.type,
    );
  }
}

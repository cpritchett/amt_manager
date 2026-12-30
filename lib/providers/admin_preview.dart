import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/device.dart';

/// Only the offline entrypoint supplies a page. The live application has no
/// route, transport or provider for changing boot settings.
final adminPreviewProvider =
    Provider<Widget Function(List<AmtDevice>)?>((ref) => null);

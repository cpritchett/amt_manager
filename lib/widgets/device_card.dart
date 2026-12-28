import 'package:material_ui/material_ui.dart';
import '../models/device.dart';
import '../utils/theme.dart';

/// Card widget for displaying an AMT device with quick actions
class DeviceCard extends StatelessWidget {
  final AmtDevice device;
  final bool showDragHandle;

  const DeviceCard({
    super.key,
    required this.device,
    this.showDragHandle = false,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor:
              device.isOnline ? AppTheme.statusOnline : AppTheme.statusOffline,
          child: Icon(
            _getDeviceIcon(),
            color: Colors.white,
          ),
        ),
        title: Text(
          device.name,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${device.ipAddress}:${device.managementPort}'),
            if (device.amtVersion.isNotEmpty)
              Text('AMT ${device.amtVersion}',
                  style: TextStyle(fontSize: 12, color: Colors.grey[600])),
            Wrap(
              spacing: 4,
              children: device.tags
                  .map((tag) => Chip(
                        label: Text(tag),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ))
                  .toList(),
            ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showDragHandle)
              const Icon(Icons.drag_handle, color: Colors.grey),
            Icon(Icons.chevron_right, color: Colors.grey[400]),
          ],
        ),
        onTap: () {
          Navigator.pushNamed(context, '/device/${device.id}');
        },
      ),
    );
  }

  IconData _getDeviceIcon() {
    if (device.model.toLowerCase().contains('laptop') ||
        device.model.toLowerCase().contains('notebook')) {
      return Icons.laptop_mac;
    } else if (device.model.toLowerCase().contains('phone') ||
        device.model.toLowerCase().contains('mobile')) {
      return Icons.phone_iphone;
    } else if (device.model.toLowerCase().contains('server')) {
      return Icons.dns;
    } else if (device.model.toLowerCase().contains('tablet')) {
      return Icons.tablet_mac;
    } else if (device.model.toLowerCase().contains('nuc') ||
        device.model.toLowerCase().contains('mini')) {
      return Icons.storage;
    } else {
      return Icons.computer;
    }
  }
}

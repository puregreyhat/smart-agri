import 'package:flutter/material.dart';

import 'farm_data.dart';
import 'water_allocation.dart';

typedef SaveZone = Future<void> Function(ZoneConfiguration value);
typedef SaveCrop = Future<void> Function(CropProfile value);
typedef SaveTank = Future<void> Function(TankSettings value);
typedef CreateCrop = Future<String?> Function();

const _moistureTargets = <String, double>{
  'Low (30%)': 30,
  'Medium (45%)': 45,
  'High (60%)': 60,
};
const _priorityLevels = <String, double>{'Low': 0, 'Medium': 0.5, 'High': 1};

String _moistureChoice(double? value) => value == null || value <= 37.5
    ? (value == null ? 'Medium (45%)' : 'Low (30%)')
    : value <= 52.5
    ? 'Medium (45%)'
    : 'High (60%)';

String _priorityChoice(double? value) => value == null || value < 0.25
    ? 'Low'
    : value < 0.75
    ? 'Medium'
    : 'High';

class ZoneManagementPage extends StatelessWidget {
  const ZoneManagementPage({
    super.key,
    required this.data,
    required this.zones,
    required this.crops,
    required this.tank,
    required this.onSaveZone,
    required this.onSaveCrop,
    required this.onSaveTank,
  });
  final FarmSnapshot data;
  final List<ZoneConfiguration> zones;
  final List<CropProfile> crops;
  final TankSettings tank;
  final SaveZone onSaveZone;
  final SaveCrop onSaveCrop;
  final SaveTank onSaveTank;

  @override
  Widget build(BuildContext context) => ListView(
    shrinkWrap: true,
    physics: const NeverScrollableScrollPhysics(),
    children: [
      const Text(
        'Zone Management',
        style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900),
      ),
      const SizedBox(height: 16),
      for (final zone in zones)
        _ZoneEditor(
          key: ValueKey('zone-${zone.id}'),
          zone: zone,
          crops: crops,
          moisture: zone.id == 1
              ? data.zones[0].moisture.toDouble()
              : data.zones[1].moisture.toDouble(),
          live: data.zones[zone.id - 1].live,
          onSave: onSaveZone,
          onCreateCrop: () async => (await _editCrop(context))?.id,
        ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: () => _editCrop(context),
        icon: const Icon(Icons.add),
        label: const Text('Add crop type'),
      ),
      if (crops.isNotEmpty) ...[
        const SizedBox(height: 8),
        const Text('Crop Types', style: TextStyle(fontWeight: FontWeight.w800)),
        for (final crop in crops)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(crop.name),
            subtitle: const Text('App-managed crop estimate'),
            trailing: IconButton(
              tooltip: 'Edit ${crop.name}',
              onPressed: () => _editCrop(context, crop),
              icon: const Icon(Icons.edit_outlined),
            ),
          ),
      ],
      const SizedBox(height: 20),
      _TankEditor(tank: tank, onSave: onSaveTank),
    ],
  );

  Future<CropProfile?> _editCrop(
    BuildContext context, [
    CropProfile? existing,
  ]) async {
    final value = await showDialog<CropProfile>(
      context: context,
      builder: (_) => _CropProfileDialog(existing: existing),
    );
    if (value == null) return null;
    try {
      await onSaveCrop(value);
    } on Object catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save crop profile: $error')),
        );
      }
      return null;
    }
    return value;
  }
}

class _CropProfileDialog extends StatefulWidget {
  const _CropProfileDialog({this.existing});
  final CropProfile? existing;

  @override
  State<_CropProfileDialog> createState() => _CropProfileDialogState();
}

class _CropProfileDialogState extends State<_CropProfileDialog> {
  late final name = TextEditingController(text: widget.existing?.name ?? '');
  final formKey = GlobalKey<FormState>();

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.existing == null ? 'Add crop type' : 'Edit crop type'),
    content: Form(
      key: formKey,
      child: TextFormField(
        controller: name,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Crop name'),
        validator: (v) => v == null || v.trim().isEmpty ? 'Required' : null,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (!formKey.currentState!.validate()) return;
          Navigator.pop(
            context,
            CropProfile(
              id:
                  widget.existing?.id ??
                  'custom-${DateTime.now().microsecondsSinceEpoch}',
              name: name.text.trim(),
              litresPerM2AtFullDeficit:
                  widget.existing?.litresPerM2AtFullDeficit ??
                  appDefaultCropDemandK,
              urgency: widget.existing?.urgency ?? appDefaultCropUrgency,
            ),
          );
        },
        child: const Text('Save crop'),
      ),
    ],
  );
}

class _ZoneEditor extends StatefulWidget {
  const _ZoneEditor({
    super.key,
    required this.zone,
    required this.crops,
    required this.moisture,
    required this.live,
    required this.onSave,
    required this.onCreateCrop,
  });
  final ZoneConfiguration zone;
  final List<CropProfile> crops;
  final double moisture;
  final bool live;
  final SaveZone onSave;
  final CreateCrop onCreateCrop;
  @override
  State<_ZoneEditor> createState() => _ZoneEditorState();
}

class _ZoneEditorState extends State<_ZoneEditor> {
  late final name = TextEditingController(text: widget.zone.name);
  late final area = TextEditingController(
    text: widget.zone.areaM2?.toString() ?? '',
  );
  late String moistureTarget = _moistureChoice(widget.zone.moistureTarget);
  late String priorityLevel = _priorityChoice(widget.zone.priority);
  late String cropId = widget.zone.cropProfileId;
  late bool enabled = widget.zone.enabled;

  @override
  void dispose() {
    name.dispose();
    area.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Zone ${widget.zone.id} · Sensor ${widget.zone.id} · Pump ${widget.zone.id}',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          Text(
            widget.live
                ? 'Current moisture ${widget.moisture.toStringAsFixed(0)}%'
                : 'Current moisture unavailable',
          ),
          TextField(
            controller: name,
            decoration: const InputDecoration(labelText: 'Zone name'),
          ),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: widget.crops.any((crop) => crop.id == cropId)
                      ? cropId
                      : null,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: 'Crop assigned to this zone',
                    hintText: widget.crops.isEmpty
                        ? 'Add a crop profile'
                        : 'Select a crop',
                  ),
                  items: widget.crops
                      .map(
                        (crop) => DropdownMenuItem(
                          value: crop.id,
                          child: Text(crop.name),
                        ),
                      )
                      .toList(),
                  onChanged: widget.crops.isEmpty
                      ? null
                      : (value) => setState(() => cropId = value ?? ''),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: 'Add crop and assign it to this zone',
                onPressed: () async {
                  final id = await widget.onCreateCrop();
                  if (id != null && mounted) setState(() => cropId = id);
                },
                icon: const Icon(Icons.add),
              ),
            ],
          ),
          TextField(
            controller: area,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Cultivated area (m²)',
            ),
          ),
          DropdownButtonFormField<String>(
            initialValue: moistureTarget,
            decoration: const InputDecoration(labelText: 'Suitable moisture'),
            items: _moistureTargets.keys
                .map(
                  (label) => DropdownMenuItem(value: label, child: Text(label)),
                )
                .toList(),
            onChanged: (value) =>
                setState(() => moistureTarget = value ?? 'Medium (45%)'),
          ),
          DropdownButtonFormField<String>(
            initialValue: priorityLevel,
            decoration: const InputDecoration(labelText: 'Priority'),
            items: _priorityLevels.keys
                .map(
                  (label) => DropdownMenuItem(value: label, child: Text(label)),
                )
                .toList(),
            onChanged: (value) =>
                setState(() => priorityLevel = value ?? 'Medium'),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Zone enabled'),
            value: enabled,
            onChanged: (v) => setState(() => enabled = v),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: () async {
                final a = double.tryParse(area.text);
                final t = _moistureTargets[moistureTarget]!;
                final p = _priorityLevels[priorityLevel]!;
                final invalid =
                    name.text.trim().isEmpty ||
                    (enabled && (cropId.isEmpty || a == null || a <= 0));
                if (invalid) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Enter a zone name. Enabled zones also need a crop and positive area.',
                      ),
                    ),
                  );
                  return;
                }
                try {
                  await widget.onSave(
                    ZoneConfiguration(
                      id: widget.zone.id,
                      name: name.text.trim(),
                      cropProfileId: cropId,
                      areaM2: a,
                      moistureTarget: t,
                      priority: p,
                      enabled: enabled,
                    ),
                  );
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Zone settings saved.')),
                    );
                  }
                } on Object catch (error) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Could not save zone: $error')),
                    );
                  }
                }
              },
              child: const Text('Save zone'),
            ),
          ),
        ],
      ),
    ),
  );
}

class _TankEditor extends StatefulWidget {
  const _TankEditor({required this.tank, required this.onSave});
  final TankSettings tank;
  final SaveTank onSave;
  @override
  State<_TankEditor> createState() => _TankEditorState();
}

class _TankEditorState extends State<_TankEditor> {
  late final capacity = TextEditingController(
    text: widget.tank.capacityLitres?.toString() ?? '',
  );
  late final reserve = TextEditingController(
    text: widget.tank.reserveLitres?.toString() ?? '',
  );
  late bool suspendOnRain = widget.tank.suspendOnRain;
  @override
  void dispose() {
    capacity.dispose();
    reserve.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Tank settings',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          TextField(
            controller: capacity,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Tank capacity (L)'),
          ),
          TextField(
            controller: reserve,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Protected reserve (L)',
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Suspend irrigation on rain'),
            value: suspendOnRain,
            onChanged: (v) => setState(() => suspendOnRain = v),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: () async {
                final c = double.tryParse(capacity.text);
                final r = double.tryParse(reserve.text);
                if (c == null || c <= 0 || r == null || r < 0 || r > c) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Enter a positive tank capacity and a reserve between zero and capacity.',
                      ),
                    ),
                  );
                  return;
                }
                await widget.onSave(
                  TankSettings(
                    capacityLitres: c,
                    reserveLitres: r,
                    referenceTemperatureC: widget.tank.referenceTemperatureC,
                    temperatureCoefficient: widget.tank.temperatureCoefficient,
                    minimumTemperatureFactor:
                        widget.tank.minimumTemperatureFactor,
                    maximumTemperatureFactor:
                        widget.tank.maximumTemperatureFactor,
                    suspendOnRain: suspendOnRain,
                  ),
                );
              },
              child: const Text('Save tank settings'),
            ),
          ),
        ],
      ),
    ),
  );
}

class WaterAllocationPage extends StatelessWidget {
  const WaterAllocationPage({
    super.key,
    required this.data,
    required this.zones,
    required this.crops,
    required this.tank,
    required this.plan,
    required this.busy,
    required this.onPreview,
    required this.onExecute,
  });
  final FarmSnapshot data;
  final List<ZoneConfiguration> zones;
  final List<CropProfile> crops;
  final TankSettings tank;
  final AllocationPlan? plan;
  final bool busy;
  final Future<void> Function() onPreview;
  final Future<void> Function() onExecute;

  @override
  Widget build(BuildContext context) {
    final p = plan;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Water Allocation',
          style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900),
        ),
        const SizedBox(height: 6),
        const Text(
          'Preview is calculated in the app; the ESP32 enforces pump safety and runtime.',
        ),
        const SizedBox(height: 14),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Available tank water: ${p?.availableLitres?.toStringAsFixed(2) ?? '—'} L',
                ),
                Text(
                  'Usable after reserve: ${p?.usableLitres?.toStringAsFixed(2) ?? '—'} L',
                ),
                Text(
                  'Temperature: ${_field(data, 'temperature') ? '${data.temperature.toStringAsFixed(1)} °C' : 'Unavailable'} · factor ${p?.temperatureFactor?.toStringAsFixed(2) ?? '—'}',
                ),
                Text(
                  'Rain: ${_field(data, 'rainDetected') ? (data.raining ? 'Detected' : 'Not detected') : 'Unavailable'}',
                ),
                Text(
                  'Allocation status: ${data.allocationStatus == 'idle' ? (data.allocationMode ? 'Running on ESP32' : 'Preview only') : data.allocationStatus.replaceAll('_', ' ')}',
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        for (var i = 0; i < 2; i++) _zoneCard(zones[i], crops, data, p),
        if (p?.reason != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              p!.reason!,
              style: const TextStyle(color: Colors.deepOrange),
            ),
          ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          children: [
            OutlinedButton.icon(
              onPressed: busy ? null : onPreview,
              icon: const Icon(Icons.calculate_outlined),
              label: const Text('Preview allocation'),
            ),
            FilledButton.icon(
              onPressed:
                  canExecuteAllocation(
                    plan: p,
                    connected: data.connected,
                    safeToRun: data.safeToRun,
                    raining: data.raining,
                    stale:
                        data.lastUpdated == null ||
                        DateTime.now().difference(data.lastUpdated!) >
                            const Duration(seconds: 6),
                    busy: busy,
                  )
                  ? onExecute
                  : null,
              icon: const Icon(Icons.play_arrow),
              label: const Text('Run sequential allocation'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const Text(
          'Estimates use user-calibrated crop K values. Runtime is estimated from current measured flow; firmware caps each pump run at its configured safety limit.',
        ),
      ],
    );
  }

  Widget _zoneCard(
    ZoneConfiguration c,
    List<CropProfile> crops,
    FarmSnapshot data,
    AllocationPlan? plan,
  ) {
    final crop = crops.where((p) => p.id == c.cropProfileId).firstOrNull;
    final result = plan?.zones.where((r) => r.zoneId == c.id).firstOrNull;
    final moistureKey = c.id == 1 ? 'soilMoisture1' : 'soilMoisture2';
    final delivered = c.id == 1
        ? data.zone1DeliveredLitres
        : data.zone2DeliveredLitres;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${c.name} · ${crop?.name ?? 'Crop not configured'}',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            Text(
              'Sensor ${c.id}: ${_field(data, moistureKey) ? '${data.zones[c.id - 1].moisture}%' : 'Unavailable'} · Pump ${c.id}: ${c.id == 1 ? (data.pump1On ? 'ON' : 'OFF') : (data.pump2On ? 'ON' : 'OFF')}',
            ),
            Text(
              'Priority score ${result?.priorityScore.toStringAsFixed(1) ?? '—'} · Demand ${result?.demandLitres.toStringAsFixed(2) ?? '—'} L · Allocation ${result?.allocatedLitres.toStringAsFixed(2) ?? '—'} L',
            ),
            Text(
              'Runtime estimate ${result?.runtimeSeconds?.toStringAsFixed(0) ?? '—'} s · Actual delivered ${delivered.toStringAsFixed(2)} L · Enabled ${c.enabled ? 'yes' : 'no'}',
            ),
          ],
        ),
      ),
    );
  }
}

bool _field(FarmSnapshot data, String key) =>
    data.hasTelemetry && !data.telemetryErrors.contains(key);

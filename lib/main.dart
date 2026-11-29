import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  runApp(const GeoCamApp());
}

class GeoCamApp extends StatelessWidget {
  const GeoCamApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'GeoCam',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: Colors.teal,
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

/// Keys used to store the last capture in SharedPreferences.
class CacheKeys {
  static const imagePath = 'last_image_path';
  static const latitude = 'last_latitude';
  static const longitude = 'last_longitude';
  static const capturedAt = 'last_captured_at';
  static const locationNote = 'last_location_note';
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final ImagePicker _picker = ImagePicker();

  String? _imagePath;
  double? _latitude;
  double? _longitude;
  DateTime? _capturedAt;
  String _locationNote = 'No photo captured yet.';

  bool _isBusy = false;
  String _busyText = '';

  @override
  void initState() {
    super.initState();
    // Load the cached capture automatically when the app starts,
    // so no manual refresh is needed after a restart.
    _loadFromCache();
  }

  // ---------------------------------------------------------------------------
  // Local caching (SharedPreferences)
  // ---------------------------------------------------------------------------

  Future<void> _loadFromCache() async {
    final prefs = await SharedPreferences.getInstance();
    final path = prefs.getString(CacheKeys.imagePath);
    final capturedAtText = prefs.getString(CacheKeys.capturedAt);

    if (!mounted) return;
    setState(() {
      // Only show the image if the file still exists on the device.
      _imagePath = (path != null && File(path).existsSync()) ? path : null;
      _latitude = prefs.getDouble(CacheKeys.latitude);
      _longitude = prefs.getDouble(CacheKeys.longitude);
      _capturedAt =
          capturedAtText != null ? DateTime.tryParse(capturedAtText) : null;
      _locationNote =
          prefs.getString(CacheKeys.locationNote) ?? 'No photo captured yet.';
    });
  }

  Future<void> _saveToCache() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(CacheKeys.imagePath, _imagePath!);
    await prefs.setString(
        CacheKeys.capturedAt, _capturedAt!.toIso8601String());
    await prefs.setString(CacheKeys.locationNote, _locationNote);

    if (_latitude != null && _longitude != null) {
      await prefs.setDouble(CacheKeys.latitude, _latitude!);
      await prefs.setDouble(CacheKeys.longitude, _longitude!);
    } else {
      // Location was not available: remove old coordinates
      // so they are not shown with the new photo.
      await prefs.remove(CacheKeys.latitude);
      await prefs.remove(CacheKeys.longitude);
    }
  }

  Future<void> _clearCache() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    if (_imagePath != null) {
      final file = File(_imagePath!);
      if (await file.exists()) await file.delete();
    }
    if (!mounted) return;
    setState(() {
      _imagePath = null;
      _latitude = null;
      _longitude = null;
      _capturedAt = null;
      _locationNote = 'No photo captured yet.';
    });
    _showMessage('Cache cleared.');
  }

  // ---------------------------------------------------------------------------
  // Camera
  // ---------------------------------------------------------------------------

  /// Opens the camera. Returns null if the user cancels or denies permission.
  Future<XFile?> _takePhoto() async {
    try {
      return await _picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 80,
        maxWidth: 1600,
      );
    } on PlatformException catch (e) {
      if (e.code == 'camera_access_denied') {
        _showPermissionDialog(
          title: 'Camera permission denied',
          message:
              'The app needs camera access to take a photo. You can allow it in App Settings.',
          onOpenSettings: Geolocator.openAppSettings,
        );
      } else {
        _showMessage('Could not open camera: ${e.message}');
      }
      return null;
    }
  }

  /// image_picker saves photos in a temporary cache folder that the system
  /// may clean up. Copy the photo into the app's documents folder so the
  /// cached path still works after the app is restarted.
  Future<String> _savePhotoPermanently(XFile photo) async {
    final dir = await getApplicationDocumentsDirectory();
    final fileName = 'photo_${DateTime.now().millisecondsSinceEpoch}.jpg';
    final saved = await File(photo.path).copy('${dir.path}/$fileName');

    // Delete the previous photo so old files do not pile up.
    if (_imagePath != null && _imagePath != saved.path) {
      final old = File(_imagePath!);
      if (await old.exists()) await old.delete();
    }
    return saved.path;
  }

  // ---------------------------------------------------------------------------
  // GPS + location permission handling
  // ---------------------------------------------------------------------------

  /// Returns the current position, or null if location is not available.
  /// Every denial case is handled, so a denied permission cannot crash the app.
  Future<Position?> _getLocation() async {
    // 1. Is the GPS / location service turned on?
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      _locationNote = 'Location service is turned off.';
      _showPermissionDialog(
        title: 'Location is off',
        message: 'Turn on location (GPS) to tag your photo with coordinates.',
        onOpenSettings: Geolocator.openLocationSettings,
      );
      return null;
    }

    // 2. Check permission, and ask the user if we do not have it yet.
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    // 3. User denied this time: keep the photo, but without coordinates.
    if (permission == LocationPermission.denied) {
      _locationNote = 'Location permission denied. Photo saved without GPS.';
      return null;
    }

    // 4. User chose "Don't ask again": the system will not show the popup
    //    any more, so guide the user to App Settings instead.
    if (permission == LocationPermission.deniedForever) {
      _locationNote = 'Location permission permanently denied.';
      _showPermissionDialog(
        title: 'Location permission needed',
        message:
            'Location permission was permanently denied. Please enable it in App Settings to tag photos.',
        onOpenSettings: Geolocator.openAppSettings,
      );
      return null;
    }

    // 5. Permission granted: get the position, with a time limit so the
    //    app never waits forever (for example indoors with no internet).
    try {
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
      _locationNote = 'Location captured.';
      return position;
    } on TimeoutException {
      // Fall back to the last position the phone already knows.
      Position? last;
      try {
        last = await Geolocator.getLastKnownPosition();
      } catch (_) {
        last = null;
      }
      _locationNote = last != null
          ? 'GPS timed out. Using last known location.'
          : 'GPS timed out. Photo saved without GPS.';
      return last;
    } catch (e) {
      _locationNote = 'Could not get location.';
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Main action: take photo -> tag GPS -> cache locally
  // ---------------------------------------------------------------------------

  Future<void> _captureAndTag() async {
    if (_isBusy) return;

    final photo = await _takePhoto();
    if (photo == null) return; // cancelled or camera denied

    setState(() {
      _isBusy = true;
      _busyText = 'Getting GPS location...';
    });

    try {
      final savedPath = await _savePhotoPermanently(photo);
      final position = await _getLocation();

      if (!mounted) return;
      setState(() {
        _imagePath = savedPath;
        _latitude = position?.latitude;
        _longitude = position?.longitude;
        _capturedAt = DateTime.now();
        _busyText = 'Saving...';
      });

      await _saveToCache();
      _showMessage(position != null
          ? 'Photo and location saved locally.'
          : 'Photo saved. $_locationNote');
    } catch (e) {
      _showMessage('Something went wrong: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _busyText = '';
        });
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  void _showMessage(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  void _showPermissionDialog({
    required String title,
    required String message,
    required Future<bool> Function() onOpenSettings,
  }) {
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              onOpenSettings();
            },
            child: const Text('Open Settings'),
          ),
        ],
      ),
    );
  }

  String _formatTime(DateTime? t) {
    if (t == null) return '-';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('GeoCam'),
        centerTitle: true,
        backgroundColor: colors.primaryContainer,
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Center(
            // Keeps the layout readable on tablets and in landscape.
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(colors),
                  const SizedBox(height: 16),
                  _buildPhotoCard(colors),
                  const SizedBox(height: 16),
                  _buildInfoCard(colors),
                  const SizedBox(height: 24),
                  _buildButtons(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(ColorScheme colors) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(Icons.travel_explore, size: 36, color: colors.secondary),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Photo + Location Tagger',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 4),
                Text('Take a photo and tag it with your GPS position. '
                    'Data is cached on this device.'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPhotoCard(ColorScheme colors) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: AspectRatio(
        aspectRatio: 4 / 3,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_imagePath != null)
              Image.file(
                File(_imagePath!),
                fit: BoxFit.cover,
                errorBuilder: (context, error, stackTrace) =>
                    _buildPlaceholder(colors, 'Image could not be loaded'),
              )
            else
              _buildPlaceholder(colors, 'No photo yet'),
            if (_isBusy)
              Container(
                color: Colors.black45,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const CircularProgressIndicator(color: Colors.white),
                    const SizedBox(height: 12),
                    Text(_busyText,
                        style: const TextStyle(color: Colors.white)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPlaceholder(ColorScheme colors, String text) {
    return Container(
      color: Colors.grey.shade200,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.photo_camera_outlined,
              size: 64, color: colors.onSurfaceVariant),
          const SizedBox(height: 8),
          Text(text, style: TextStyle(color: colors.onSurfaceVariant)),
        ],
      ),
    );
  }

  Widget _buildInfoCard(ColorScheme colors) {
    final hasLocation = _latitude != null && _longitude != null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Last Capture',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const Divider(),
            _infoRow(Icons.north, 'Latitude',
                hasLocation ? _latitude!.toStringAsFixed(6) : 'Not available'),
            _infoRow(Icons.east, 'Longitude',
                hasLocation ? _longitude!.toStringAsFixed(6) : 'Not available'),
            _infoRow(Icons.schedule, 'Captured at', _formatTime(_capturedAt)),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: hasLocation
                    ? Colors.green.shade50
                    : Colors.orange.shade50,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    hasLocation ? Icons.check_circle : Icons.info_outline,
                    color: hasLocation ? Colors.green : Colors.orange,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_locationNote)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 12),
          Text('$label:', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(width: 8),
          // Expanded + ellipsis prevents overflow on small screens.
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildButtons() {
    return Row(
      children: [
        Expanded(
          flex: 2,
          child: FilledButton.icon(
            onPressed: _isBusy ? null : _captureAndTag,
            icon: const Icon(Icons.camera_alt),
            label: const Text('Capture & Tag'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: _isBusy || _imagePath == null ? null : _clearCache,
            icon: const Icon(Icons.delete_outline),
            label: const Text('Clear'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
            ),
          ),
        ),
      ],
    );
  }
}

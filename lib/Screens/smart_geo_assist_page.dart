import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../Models/Geo_place.dart';

class SmartGeoAssistPage extends StatefulWidget {
  const SmartGeoAssistPage({super.key});

  @override
  State<SmartGeoAssistPage> createState() => _SmartGeoAssistPageState();
}

class _SmartGeoAssistPageState extends State<SmartGeoAssistPage> {
  // Les cinq lieux de démonstration (données fictives)
  final List<GeoPlace> places = [
    GeoPlace(
      id: 'bibliotheque',
      name: 'Bibliothèque démo',
      type: 'étude',
      description: 'Calme, lecture, travail individuel',
      lat: 33.586,
      lon: -7.611,
    ),
    GeoPlace(
      id: 'cowork',
      name: 'Coworking démo',
      type: 'travail',
      description: 'Wi-Fi, projet, réunion',
      lat: 33.574,
      lon: -7.597,
    ),
    GeoPlace(
      id: 'impression',
      name: 'Impression démo',
      type: 'service',
      description: 'Photocopie, impression, reliure',
      lat: 33.567,
      lon: -7.615,
    ),
    GeoPlace(
      id: 'restauration',
      name: 'Restauration démo',
      type: 'repas',
      description: 'Déjeuner, pause, restauration',
      lat: 33.578,
      lon: -7.581,
    ),
    GeoPlace(
      id: 'salle',
      name: 'Salle de travail démo',
      type: 'étude',
      description: 'Révisions, groupe, travail calme',
      lat: 33.563,
      lon: -7.600,
    ),
  ];

  // Le lieu cliqué (null tant qu'aucun marqueur n'est sélectionné)
  GeoPlace? selectedPlace;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.purple,
        title: const Text(
          "Smart Geo Assistant",
          style: TextStyle(
            color: Colors.white,
            fontSize: 30,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: FlutterMap(
              options: const MapOptions(
                initialCenter: LatLng(33.5731, -7.5898),
                initialZoom: 12,
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.applicationName',
                ),
                MarkerLayer(
                  // Chaque GeoPlace de la liste devient un Marker
                  markers: places.map((place) {
                    final isSelected = place.id == selectedPlace?.id;
                    return Marker(
                      point: LatLng(place.lat, place.lon),
                      width: 48,
                      height: 48,
                      // Place la pointe de l'icône sur les coordonnées
                      alignment: Alignment.topCenter,
                      child: GestureDetector(
                        onTap: () {
                          setState(() {
                            selectedPlace = place;
                          });
                        },
                        child: Icon(
                          Icons.location_pin,
                          size: 48,
                          color: isSelected ? Colors.red : Colors.purple,
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const RichAttributionWidget(
                  attributions: [
                    TextSourceAttribution('OpenStreetMap contributors'),
                  ],
                ),
              ],
            ),
          ),
          // La fiche du lieu, sous la carte
          SafeArea(
            top: false,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              child: selectedPlace == null
                  ? const Text(
                'Cliquez sur un marqueur pour voir les détails.',
                textAlign: TextAlign.center,
              )
                  : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    selectedPlace!.name,
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: Colors.purple,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(selectedPlace!.description),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
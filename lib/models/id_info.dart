/// Shared lightweight reference types from the VEX Events API.
library;

class IdInfo {
  final int id;
  final String name;
  final String? code;

  const IdInfo({required this.id, required this.name, this.code});

  factory IdInfo.fromJson(Map<String, dynamic> json) => IdInfo(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: json['name'] as String? ?? '',
        code: json['code'] as String?,
      );

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'code': code};

  @override
  String toString() => name.isEmpty ? '#$id' : name;
}

class Coordinates {
  final double? lat;
  final double? lon;

  const Coordinates({this.lat, this.lon});

  factory Coordinates.fromJson(Map<String, dynamic> json) => Coordinates(
        lat: (json['lat'] as num?)?.toDouble(),
        lon: (json['lon'] as num?)?.toDouble(),
      );

  Map<String, dynamic> toJson() => {'lat': lat, 'lon': lon};
}

class Location {
  final String? venue;
  final String? address1;
  final String? address2;
  final String? city;
  final String? region;
  final String? postcode;
  final String? country;
  final Coordinates? coordinates;

  const Location({
    this.venue,
    this.address1,
    this.address2,
    this.city,
    this.region,
    this.postcode,
    this.country,
    this.coordinates,
  });

  factory Location.fromJson(Map<String, dynamic> json) => Location(
        venue: json['venue'] as String?,
        address1: json['address_1'] as String?,
        address2: json['address_2'] as String?,
        city: json['city'] as String?,
        region: json['region'] as String?,
        postcode: json['postcode'] as String?,
        country: json['country'] as String?,
        coordinates: json['coordinates'] is Map<String, dynamic>
            ? Coordinates.fromJson(json['coordinates'] as Map<String, dynamic>)
            : null,
      );

  Map<String, dynamic> toJson() => {
        'venue': venue,
        'address_1': address1,
        'address_2': address2,
        'city': city,
        'region': region,
        'postcode': postcode,
        'country': country,
        'coordinates': coordinates?.toJson(),
      };

  /// "Venue · City, Region" with graceful degradation.
  String get display {
    final parts = <String>[
      if (venue != null && venue!.isNotEmpty) venue!,
      [
        if (city != null && city!.isNotEmpty) city!,
        if (region != null && region!.isNotEmpty) region!,
      ].join(', '),
    ].where((p) => p.isNotEmpty).toList();
    return parts.isEmpty ? 'Location TBD' : parts.join(' · ');
  }
}

class Division {
  final int id;
  final String name;
  final int? order;

  const Division({required this.id, required this.name, this.order});

  factory Division.fromJson(Map<String, dynamic> json) => Division(
        id: (json['id'] as num?)?.toInt() ?? 1,
        name: json['name'] as String? ?? 'Division',
        order: (json['order'] as num?)?.toInt(),
      );

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'order': order};
}

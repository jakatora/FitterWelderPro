/// Columns that hold an absolute photo path and therefore need re-anchoring
/// after a restore, keyed by table.
const Map<String, String> kPhotoPathColumns = {
  'heat_photos': 'image_path',
  'component_heats': 'image_path',
  // v21: skan certyfikatu uprawnień spawacza i plik WPS (PDF / zdjęcie).
  // Oba kopiowane do <documents>/heat_photos (persistPickedHeatPhoto), więc
  // lecą w archiwum razem z katalogiem i muszą być przepięte przy restore
  // tak samo jak zdjęcia wytopów.
  'welder_certificates': 'photo_path',
  'wps_library': 'attachment_path',
  // v24: zdjęcie izometryku przy zapisanym odczycie skanera — kopia
  // w <documents>/heat_photos, jak wyżej.
  'iso_scans': 'image_path',
  'iso_drawings': 'site_photo_path',
};

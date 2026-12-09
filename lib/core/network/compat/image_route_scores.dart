import 'package:parfait_native/parfait_native.dart' as native;

/// One finished image transfer's verdict on the route candidate it took.
class ImageRouteSample {
  const ImageRouteSample(
    this.candidate,
    this.cost, {
    required this.failed,
    required this.at,
  });

  /// A body that arrived in full: its time normalised to a 100 KB image, so
  /// thumbnails and originals compare.
  factory ImageRouteSample.load(
    String candidate, {
    required Duration headers,
    required Duration total,
    required int bytes,
    required DateTime at,
  }) {
    final cost = native.netImageRouteSampleCost(
      headersUs: headers.inMicroseconds,
      totalUs: total.inMicroseconds,
      bytes: bytes,
    );
    return ImageRouteSample(candidate, cost, failed: false, at: at);
  }

  /// A body that stalled for the idle budget, or a failure before it.
  factory ImageRouteSample.failure(String candidate, {required DateTime at}) =>
      ImageRouteSample(
        candidate,
        ImageRouteScores.failureCost,
        failed: true,
        at: at,
      );

  factory ImageRouteSample.fromJson(Map<String, Object?> json) =>
      ImageRouteSample(
        json['candidate']! as String,
        (json['cost']! as num).toDouble(),
        failed: json['failed']! as bool,
        at: DateTime.fromMillisecondsSinceEpoch(json['at']! as int),
      );

  final String candidate;

  /// Seconds.
  final double cost;
  final bool failed;
  final DateTime at;

  Map<String, Object> toJson() => {
    'candidate': candidate,
    'cost': cost,
    'failed': failed,
    'at': at.millisecondsSinceEpoch,
  };
}

/// What a network taught about one candidate: kept per network identity,
/// and the start of a new board on that network.
class ImageRouteScore {
  const ImageRouteScore({
    required this.cost,
    required this.weight,
    required this.failureShare,
    required this.at,
    this.servesRanges = true,
  });

  /// Skips fields that are missing or of the wrong type: a damaged entry
  /// is relearned.
  static ImageRouteScore? fromJson(Object? json) {
    if (json is! Map) return null;
    final cost = json['cost'];
    final weight = json['weight'];
    final failureShare = json['failureShare'];
    final at = json['at'];
    if (cost is! num || weight is! num || failureShare is! num || at is! int) {
      return null;
    }
    return ImageRouteScore(
      cost: cost.toDouble(),
      weight: weight.toDouble(),
      failureShare: failureShare.toDouble(),
      at: DateTime.fromMillisecondsSinceEpoch(at),
      servesRanges: json['servesRanges'] != false,
    );
  }

  /// Expected seconds for a 100 KB image.
  final double cost;

  /// How many recent samples [cost] stands for.
  final double weight;
  final double failureShare;

  /// When the last sample came.
  final DateTime at;

  /// False once the candidate answered a `Range` request with the whole
  /// file.
  final bool servesRanges;

  Map<String, Object> toJson() => {
    'cost': cost,
    'weight': weight,
    'failureShare': failureShare,
    'at': at.millisecondsSinceEpoch,
    if (!servesRanges) 'servesRanges': false,
  };
}

/// One image route candidate as the network page shows it, without its
/// address.
class ImageRouteStanding {
  const ImageRouteStanding({
    this.cloudflare,
    this.colo,
    required this.cost,
    required this.failureShare,
    required this.inUse,
  });

  factory ImageRouteStanding.fromJson(Map<String, Object?> json) =>
      ImageRouteStanding(
        cloudflare: json['cloudflare'] as int?,
        colo: json['colo'] as String?,
        cost: (json['cost']! as num).toDouble(),
        failureShare: (json['failureShare']! as num).toDouble(),
        inUse: json['inUse']! as bool,
      );

  /// The Cloudflare front's number, from 1; null for pixiv's origin.
  final int? cloudflare;

  /// The Cloudflare colo the front lands in, such as `HKG`, once known.
  final String? colo;

  /// Expected seconds for a 100 KB image.
  final double cost;
  final double failureShare;

  /// Whether visible loads go to it now.
  final bool inUse;

  Map<String, Object?> toJson() => {
    'cloudflare': cloudflare,
    'colo': colo,
    'cost': cost,
    'failureShare': failureShare,
    'inUse': inUse,
  };
}

/// Learns which route loads pixiv's images best on one network, from the
/// images themselves. Backed by `parfait-core::net::scores` via `parfait_native`.
class ImageRouteScores {
  ImageRouteScores({
    Map<String, ImageRouteScore> seed = const {},
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       _native = native.netImageRouteScoresNew() {
    if (seed.isNotEmpty) this.seed(seed);
  }

  static const halfLife = Duration(minutes: 10);
  static const maxWeight = 6.0;

  /// What a stall or a failure costs, in seconds: about what a stalled
  /// visible image costs its viewer.
  static const failureCost = 12.0;

  /// Another candidate takes over only when it is at least 15 % cheaper.
  static const switchRatio = 0.85;

  /// A candidate with no sample this recent is explored.
  static const exploreAfter = Duration(minutes: 10);

  /// An exploring request that never reports frees the slot after this.
  static const exploreLease = Duration(seconds: 30);

  final DateTime Function() _clock;
  final native.NativeImageRouteScores _native;

  /// The candidate foreground requests go to, once one has been chosen.
  String? get chosen => native.netImageRouteScoresChosen(board: _native);

  /// [candidates] in the order a request tries them.
  List<String> order(List<String> candidates, {bool background = false}) {
    if (candidates.isEmpty) return const [];
    return native.netImageRouteScoresOrder(
      board: _native,
      candidates: candidates,
      background: background,
      nowMs: _clock().millisecondsSinceEpoch,
    );
  }

  void record(ImageRouteSample sample) {
    native.netImageRouteScoresRecord(
      board: _native,
      sample: native.ImageRouteSampleDto(
        candidate: sample.candidate,
        cost: sample.cost,
        failed: sample.failed,
        atMs: sample.at.millisecondsSinceEpoch,
      ),
      nowMs: _clock().millisecondsSinceEpoch,
    );
  }

  /// Frees the exploring slot when [candidate] holds it and its request
  /// ended without a sample.
  void release(String candidate) {
    native.netImageRouteScoresRelease(board: _native, candidate: candidate);
  }

  /// Records whether [candidate] answered a `Range` request with a range.
  void noteRanges(String candidate, {required bool served}) {
    native.netImageRouteScoresNoteRanges(
      board: _native,
      candidate: candidate,
      served: served,
    );
  }

  bool servesRanges(String candidate) => native.netImageRouteScoresServesRanges(
    board: _native,
    candidate: candidate,
  );

  /// What this board has learned, to persist or to seed another board.
  Map<String, ImageRouteScore> snapshot() {
    final entries = native.netImageRouteScoresSnapshot(
      board: _native,
      nowMs: _clock().millisecondsSinceEpoch,
    );
    return {
      for (final e in entries)
        e.candidate: ImageRouteScore(
          cost: e.cost,
          weight: e.weight,
          failureShare: e.failureShare,
          at: DateTime.fromMillisecondsSinceEpoch(e.atMs),
          servesRanges: e.servesRanges,
        ),
    };
  }

  /// Adds what another board learned: its samples, at their age, and its
  /// costs as the priors of the candidates this board has not seen.
  void seed(Map<String, ImageRouteScore> scores) {
    if (scores.isEmpty) return;
    native.netImageRouteScoresSeed(
      board: _native,
      scores: [
        for (final MapEntry(key: candidate, value: score) in scores.entries)
          native.ImageRouteScoreEntryDto(
            candidate: candidate,
            cost: score.cost,
            weight: score.weight,
            failureShare: score.failureShare,
            atMs: score.at.millisecondsSinceEpoch,
            servesRanges: score.servesRanges,
          ),
      ],
      nowMs: _clock().millisecondsSinceEpoch,
    );
  }
}

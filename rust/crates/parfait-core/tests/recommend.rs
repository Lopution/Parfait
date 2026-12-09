use std::collections::{HashMap, HashSet};

use parfait_core::recommend::{
    apply_author_diversity, apply_oon_multiplier, build_negative_skip_evidence,
    build_taste_profile, dwell_weight_for_duration_ms, extract_rare_work_tags, is_generic_stop_tag,
    normalize_tag_key, parse_iso8601_utc_micros, predict_action_probabilities, rank_candidates,
    recency_decay_micros, tag_specificity_multiplier, ActionHeadEvidence, CandidateSource,
    CandidateWork, ExplorationTilt, ImpressionRecord, MuteFilter, NegativeSkipEvidence,
    ProfileSuppression, ProfileSuppressionKind, RecommendationContentType,
    RecommendationReasonKind, RecommendationSignal, RecommendationSignalKind, SoftDislikeEntry,
    SoftDislikeTargetKind, TagFoldTable, TasteProfile, WorkSubtype, MICROSECONDS_PER_DAY,
};

const HOUR_MICROS: i64 = 3_600_000_000;

fn now_micros() -> i64 {
    // 2026-12-03T12:00:00Z
    parse_iso8601_utc_micros("2026-12-03T12:00:00Z").expect("valid UTC timestamp")
}

#[allow(clippy::too_many_arguments)]
fn make_signal(
    work_id: i64,
    author_id: i64,
    tags: &[&str],
    author_name: &str,
    kind: RecommendationSignalKind,
    weight: f64,
    subtype: WorkSubtype,
    age_micros: i64,
) -> RecommendationSignal {
    RecommendationSignal {
        account_id: "a1".to_owned(),
        content_type: RecommendationContentType::Illust,
        work_subtype: subtype,
        work_id,
        author_id,
        author_name: author_name.to_owned(),
        signal_kind: kind,
        weight,
        tags: tags.iter().map(|s| (*s).to_owned()).collect(),
        occurred_at_micros: now_micros() - age_micros,
    }
}

fn make_cand(
    work_id: i64,
    author_id: i64,
    tags: &[&str],
    source: CandidateSource,
    related_hit_count: i64,
    total_bookmarks: i64,
    total_view: i64,
) -> CandidateWork {
    CandidateWork {
        work_id,
        author_id,
        author_is_followed: false,
        tags: tags.iter().map(|s| (*s).to_owned()).collect(),
        total_bookmarks,
        total_view,
        create_date: Some("2026-12-01T10:00:00Z".to_owned()),
        source,
        related_hit_count,
    }
}

fn assert_close(actual: f64, expected: f64, tol: f64) {
    assert!(
        (actual - expected).abs() <= tol,
        "expected {expected} ± {tol}, got {actual} (diff {})",
        (actual - expected).abs()
    );
}

#[test]
fn iso8601_parser_handles_utc_offsets_fractional_and_invalid() {
    let utc = parse_iso8601_utc_micros("2026-09-01T00:00:00Z").unwrap();
    let jst = parse_iso8601_utc_micros("2026-09-01T09:00:00+09:00").unwrap();
    assert_eq!(utc, jst);

    let frac = parse_iso8601_utc_micros("2026-09-01T00:00:00.25Z").unwrap();
    assert_eq!(frac - utc, 250_000);

    let date_only = parse_iso8601_utc_micros("2026-09-01").unwrap();
    assert_eq!(date_only, utc);

    let leap = parse_iso8601_utc_micros("2024-02-29T12:00:00Z");
    assert!(leap.is_some());
    assert!(parse_iso8601_utc_micros("2026-02-29T12:00:00Z").is_none());
    assert!(parse_iso8601_utc_micros("not-a-date").is_none());
    assert!(parse_iso8601_utc_micros("").is_none());
}

#[test]
fn tiers_dwell_weights_dampens_stop_tags_and_folds_translated_tags() {
    assert_close(dwell_weight_for_duration_ms(1999), 0.0, 1e-12);
    assert_close(dwell_weight_for_duration_ms(5000), 0.4, 1e-12);
    assert_close(dwell_weight_for_duration_ms(15000), 1.0, 1e-12);
    assert_close(
        dwell_weight_for_duration_ms(60000),
        (1.0 + 0.5 * (60.0_f64 / 25.0 + 1.0).ln()).min(1.8),
        1e-12,
    );
    assert_close(dwell_weight_for_duration_ms(600_000), 1.8, 1e-12);

    assert_close(
        recency_decay_micros(21 * MICROSECONDS_PER_DAY, 21.0),
        0.5,
        1e-12,
    );
    assert_close(recency_decay_micros(-5000, 21.0), 1.0, 1e-12);

    for stop in [
        "10000users入り",
        "オリジナル",
        "原创",
        "девушка",
        "r-18",
        "aiイラスト",
    ] {
        assert!(is_generic_stop_tag(stop), "expected stop tag: {stop}");
    }
    assert!(!is_generic_stop_tag("users入り"));
    assert!(!is_generic_stop_tag("abcusers入り"));
    assert!(!is_generic_stop_tag("初音ミク"));

    assert_eq!(normalize_tag_key("  BlueArchive  "), "bluearchive");
    assert_close(tag_specificity_multiplier("オリジナル", 1, 10), 0.08, 1e-12);
    assert_close(tag_specificity_multiplier("初音ミク", 1, 10), 1.0, 1e-12);
    let idf_val = tag_specificity_multiplier("初音ミク", 5, 100);
    let expected_idf = ((1.0 + 100.0_f64 / 6.0).ln() / (1.0 + 50.0_f64).ln()).clamp(0.15, 1.0);
    assert_close(idf_val, expected_idf, 1e-12);

    let mut fold = TagFoldTable::new();
    fold.observe_tags([("初音ミク", Some("初音未来")), ("オリジナル", Some("原创"))]);

    let rare = extract_rare_work_tags(
        &[
            "オリジナル".to_owned(),
            "初音未来".to_owned(),
            "初音ミク".to_owned(),
            "星空".to_owned(),
        ],
        Some(&fold),
        4,
    );
    assert_eq!(
        rare,
        vec![
            ("初音ミク".to_owned(), "初音ミク".to_owned()),
            ("星空".to_owned(), "星空".to_owned()),
        ]
    );

    let profile = build_taste_profile(
        &[
            make_signal(
                1,
                10,
                &["初音ミク", "初音未来", "10000users入り", "オリジナル"],
                "Alice",
                RecommendationSignalKind::Bookmark,
                3.0,
                WorkSubtype::Illust,
                MICROSECONDS_PER_DAY,
            ),
            make_signal(
                2,
                0,
                &["サイバーパンク"],
                "",
                RecommendationSignalKind::Dwell,
                1.0,
                WorkSubtype::Manga,
                22 * MICROSECONDS_PER_DAY,
            ),
        ],
        &[],
        &[],
        now_micros(),
        Some(&fold),
        None,
    );

    let keys: Vec<&str> = profile
        .top_tags
        .iter()
        .map(|t| t.canonical_key.as_str())
        .collect();
    assert!(keys.contains(&"初音ミク"));
    assert!(!keys.contains(&"初音未来"));
    assert!(profile.tag_weights["初音ミク"] > profile.tag_weights["オリジナル"] * 5.0);
    assert_eq!(
        profile.author_weights.keys().copied().collect::<Vec<_>>(),
        vec![10]
    );
    assert_eq!(
        profile
            .illust_seeds
            .iter()
            .map(|s| s.work_id)
            .collect::<Vec<_>>(),
        vec![1]
    );
    assert_eq!(
        profile
            .manga_seeds
            .iter()
            .map(|s| s.work_id)
            .collect::<Vec<_>>(),
        vec![2]
    );
}

#[test]
fn respects_suppressions_mutes_and_decays_older_signals() {
    let profile = build_taste_profile(
        &[
            make_signal(
                1,
                11,
                &["recent_tag", "suppressed_tag", "muted_tag"],
                "Recent",
                RecommendationSignalKind::Bookmark,
                3.0,
                WorkSubtype::Illust,
                MICROSECONDS_PER_DAY,
            ),
            make_signal(
                2,
                12,
                &["stale_tag"],
                "Stale",
                RecommendationSignalKind::Bookmark,
                3.0,
                WorkSubtype::Illust,
                42 * MICROSECONDS_PER_DAY,
            ),
        ],
        &[],
        &[
            ProfileSuppression {
                content_type: RecommendationContentType::Illust,
                target_kind: ProfileSuppressionKind::Tag,
                target_key: "suppressed_tag".to_owned(),
                display_label: "suppressed_tag".to_owned(),
                created_at_micros: now_micros(),
            },
            ProfileSuppression {
                content_type: RecommendationContentType::Illust,
                target_kind: ProfileSuppressionKind::Author,
                target_key: "11".to_owned(),
                display_label: "Recent".to_owned(),
                created_at_micros: now_micros(),
            },
        ],
        now_micros(),
        None,
        Some(&MuteFilter {
            tags: HashSet::from(["muted_tag".to_owned()]),
            user_ids: HashSet::new(),
            work_ids: HashSet::new(),
        }),
    );

    assert!(!profile.tag_weights.contains_key("suppressed_tag"));
    assert!(!profile.tag_weights.contains_key("muted_tag"));
    assert!(!profile.author_weights.contains_key(&11));
    assert!(profile.tag_weights["recent_tag"] > profile.tag_weights["stale_tag"] * 3.0);
}

#[test]
fn folds_aliases_excludes_stop_tags_separates_heads_and_diversifies_seeds() {
    let profile = build_taste_profile(
        &[
            make_signal(
                1,
                11,
                &[
                    "ブルーアーカイブ",
                    "ブルアカ",
                    "BlueArchive",
                    "イラスト",
                    "女の子",
                ],
                "BA11",
                RecommendationSignalKind::Bookmark,
                3.0,
                WorkSubtype::Illust,
                HOUR_MICROS,
            ),
            make_signal(
                2,
                11,
                &[
                    "ブルーアーカイブ",
                    "ブルアカ",
                    "BlueArchive",
                    "イラスト",
                    "女の子",
                ],
                "BA11",
                RecommendationSignalKind::Bookmark,
                3.0,
                WorkSubtype::Illust,
                2 * HOUR_MICROS,
            ),
            make_signal(
                3,
                12,
                &["ブルーアーカイブ", "ブルアカ", "BlueArchive"],
                "BA12",
                RecommendationSignalKind::Bookmark,
                2.5,
                WorkSubtype::Illust,
                3 * HOUR_MICROS,
            ),
            make_signal(
                4,
                21,
                &["夕焼け", "風景画"],
                "DLArtist",
                RecommendationSignalKind::Download,
                2.5,
                WorkSubtype::Illust,
                4 * HOUR_MICROS,
            ),
        ],
        &[],
        &[],
        now_micros(),
        None,
        None,
    );

    let top_keys: Vec<&str> = profile
        .top_tags
        .iter()
        .map(|t| t.canonical_key.as_str())
        .collect();
    assert!(!top_keys.contains(&"イラスト"));
    assert!(!top_keys.contains(&"女の子"));

    let ba_matches: Vec<&str> = top_keys
        .iter()
        .copied()
        .filter(|&k| k == "ブルーアーカイブ" || k == "ブルアカ" || k == "bluearchive")
        .collect();
    assert_eq!(ba_matches.len(), 1);
    let ba_root = ba_matches[0];

    assert!(
        profile
            .bookmark_evidence
            .tag_weights
            .get(ba_root)
            .copied()
            .unwrap_or(0.0)
            > profile
                .bookmark_evidence
                .tag_weights
                .get("夕焼け")
                .copied()
                .unwrap_or(0.0)
    );
    assert!(
        profile
            .download_evidence
            .tag_weights
            .get("夕焼け")
            .copied()
            .unwrap_or(0.0)
            > profile
                .download_evidence
                .tag_weights
                .get(ba_root)
                .copied()
                .unwrap_or(0.0)
    );
    assert_close(profile.download_evidence.author_weights[&21], 1.0, 1e-12);
    assert_close(profile.bookmark_evidence.author_weights[&11], 1.0, 1e-12);

    assert_eq!(profile.illust_seeds.len(), 4);
    let top3_authors: HashSet<i64> = profile
        .illust_seeds
        .iter()
        .take(3)
        .map(|s| s.author_id)
        .collect();
    assert_eq!(top3_authors, HashSet::from([11, 12, 21]));
}

#[test]
fn scorer_applies_diversity_seen_dislikes_explore_and_negative_decay() {
    let warm = TasteProfile {
        positive_signal_count: 10,
        tag_weights: HashMap::from([("cyberpunk".to_owned(), 1.0), ("mecha".to_owned(), 0.8)]),
        author_weights: HashMap::from([(100, 0.9)]),
        disliked_work_ids: HashSet::from([999]),
        disliked_tag_penalties: HashMap::from([("gore".to_owned(), 1.5)]),
        disliked_author_penalties: HashMap::from([(500, 1.5)]),
        ..TasteProfile::default()
    };

    let mut candidates = vec![make_cand(
        999,
        100,
        &["cyberpunk"],
        CandidateSource::OfficialRecommended,
        0,
        120,
        1000,
    )];
    for i in 1..=4 {
        candidates.push(make_cand(
            i,
            100,
            &["cyberpunk"],
            CandidateSource::OfficialRecommended,
            0,
            120,
            1000,
        ));
    }
    candidates.push(make_cand(
        10,
        200,
        &["cyberpunk", "mecha"],
        CandidateSource::RelatedSeed,
        0,
        120,
        1000,
    ));
    candidates.push(make_cand(
        12,
        202,
        &["cyberpunk", "mecha"],
        CandidateSource::OfficialRecommended,
        0,
        120,
        1000,
    ));
    candidates.push(make_cand(
        11,
        201,
        &["cyberpunk"],
        CandidateSource::OfficialRecommended,
        0,
        120,
        1000,
    ));
    for i in 20..25 {
        candidates.push(CandidateWork {
            work_id: i,
            author_id: 300 + i,
            author_is_followed: false,
            tags: vec![format!("watercolor_{i}")],
            total_bookmarks: 4000,
            total_view: 18000,
            create_date: Some("2026-12-01T10:00:00Z".to_owned()),
            source: CandidateSource::OfficialRecommended,
            related_hit_count: 0,
        });
    }

    let viewed = HashSet::from([11]);
    let balanced = rank_candidates(
        &candidates,
        &warm,
        ExplorationTilt::Balanced,
        now_micros(),
        8,
        &viewed,
        &HashMap::new(),
        &NegativeSkipEvidence::default(),
        &HashSet::new(),
        None,
        None,
    );
    let explore = rank_candidates(
        &candidates,
        &warm,
        ExplorationTilt::Explore,
        now_micros(),
        8,
        &viewed,
        &HashMap::new(),
        &NegativeSkipEvidence::default(),
        &HashSet::new(),
        None,
        None,
    );

    let ids: Vec<i64> = balanced
        .selected
        .iter()
        .map(|s| candidates[s.candidate_index].work_id)
        .collect();
    assert!(!ids.contains(&999));
    let top3_a100 = balanced
        .selected
        .iter()
        .take(3)
        .filter(|s| candidates[s.candidate_index].author_id == 100)
        .count();
    assert!(top3_a100 <= 1);
    let pos10 = ids.iter().position(|&id| id == 10).unwrap();
    let pos11 = ids.iter().position(|&id| id == 11).unwrap_or(99);
    assert!(pos10 < pos11);

    let bal_explore = balanced
        .selected
        .iter()
        .filter(|s| s.reason == RecommendationReasonKind::ExplorePick)
        .count();
    let exp_explore = explore
        .selected
        .iter()
        .filter(|s| s.reason == RecommendationReasonKind::ExplorePick)
        .count();
    assert!(exp_explore > bal_explore);

    // Negative diversity decay demotes repeated authors symmetrically.
    let neg_cands: Vec<CandidateWork> = (1..=3)
        .map(|i| {
            make_cand(
                i,
                500,
                &["gore"],
                CandidateSource::OfficialRecommended,
                0,
                120,
                1000,
            )
        })
        .collect();
    let neg_ranked = rank_candidates(
        &neg_cands,
        &warm,
        ExplorationTilt::Focused,
        now_micros(),
        3,
        &HashSet::new(),
        &HashMap::new(),
        &NegativeSkipEvidence::default(),
        &HashSet::new(),
        Some(&MuteFilter {
            tags: HashSet::from(["gore".to_owned()]),
            user_ids: HashSet::new(),
            work_ids: HashSet::new(),
        }),
        None,
    );
    assert_eq!(neg_ranked.selected.len(), 3);
    assert!(neg_ranked.selected[0].final_score < 0.0);
    assert!(neg_ranked.selected[1].final_score < neg_ranked.selected[0].final_score);
    assert!(neg_ranked.selected[2].final_score < neg_ranked.selected[1].final_score);
}

#[test]
fn multi_head_probabilities_cf_oon_and_author_diversity_formula_match_exact() {
    let profile = TasteProfile {
        positive_signal_count: 12,
        tag_weights: HashMap::from([
            ("bookmarked_tag".to_owned(), 1.0),
            ("downloaded_tag".to_owned(), 0.9),
            ("ignored_theme".to_owned(), 0.3),
        ]),
        author_weights: HashMap::from([(10, 1.0), (20, 0.9)]),
        dwell_evidence: ActionHeadEvidence {
            tag_weights: HashMap::from([
                ("bookmarked_tag".to_owned(), 0.9),
                ("downloaded_tag".to_owned(), 0.9),
            ]),
            author_weights: HashMap::from([(10, 0.9), (20, 0.9)]),
        },
        bookmark_evidence: ActionHeadEvidence {
            tag_weights: HashMap::from([("bookmarked_tag".to_owned(), 1.0)]),
            author_weights: HashMap::from([(10, 1.0)]),
        },
        download_evidence: ActionHeadEvidence {
            tag_weights: HashMap::from([("downloaded_tag".to_owned(), 1.0)]),
            author_weights: HashMap::from([(20, 1.0)]),
        },
        disliked_tag_penalties: HashMap::from([("disliked_tag".to_owned(), 1.2)]),
        positive_work_ids: HashSet::from([1]),
        ..TasteProfile::default()
    };

    let impressions: Vec<ImpressionRecord> = (100..105)
        .map(|i| ImpressionRecord {
            work_id: i,
            show_count: 1,
            author_id: 700,
            tags: vec!["ignored_theme".to_owned()],
        })
        .collect();
    let skip = build_negative_skip_evidence(&impressions, &HashSet::from([1]), &profile, None);
    assert!(
        skip.tag_skip_rates
            .get("ignored_theme")
            .copied()
            .unwrap_or(0.0)
            > 0.0
    );
    assert!(skip.author_skip_rates.get(&700).copied().unwrap_or(0.0) > 0.0);

    let predict = |id: i64, author_id: i64, tags: &[&str]| {
        let cand = make_cand(
            id,
            author_id,
            tags,
            CandidateSource::OfficialRecommended,
            0,
            120,
            1000,
        );
        let canonical: Vec<String> = tags.iter().map(|s| (*s).to_owned()).collect();
        predict_action_probabilities(
            &cand,
            &canonical,
            &profile,
            &skip,
            &HashSet::new(),
            &HashMap::new(),
            10,
            now_micros(),
        )
        .predictions
    };

    let bm = predict(1, 10, &["bookmarked_tag"]);
    let dl = predict(2, 20, &["downloaded_tag"]);
    let neg = predict(3, 700, &["disliked_tag", "ignored_theme"]);
    assert!(bm.p_bookmark > 0.0 && bm.p_bookmark < 1.0);
    assert!(dl.p_download > 0.0 && dl.p_download < 1.0);
    assert!(neg.p_negative > 0.0 && neg.p_negative < 1.0);
    assert!(bm.p_bookmark > dl.p_bookmark);
    assert!(dl.p_download > bm.p_download);
    assert!(neg.p_negative > bm.p_negative * 5.0);

    // Multi-seed CF co-occurrence.
    let cf_cands = vec![
        make_cand(
            10,
            1,
            &["unseen"],
            CandidateSource::RelatedSeed,
            1,
            120,
            1000,
        ),
        make_cand(
            11,
            2,
            &["unseen"],
            CandidateSource::RelatedSeed,
            3,
            120,
            1000,
        ),
    ];
    let cf = rank_candidates(
        &cf_cands,
        &profile,
        ExplorationTilt::Focused,
        now_micros(),
        2,
        &HashSet::new(),
        &HashMap::new(),
        &NegativeSkipEvidence::default(),
        &HashSet::new(),
        None,
        None,
    );
    assert_eq!(cf_cands[cf.selected[0].candidate_index].work_id, 11);

    // OonScorer.
    let oon_cands = vec![
        make_cand(
            20,
            30,
            &["other"],
            CandidateSource::InNetworkFollow,
            0,
            120,
            1000,
        ),
        make_cand(
            21,
            31,
            &["other"],
            CandidateSource::OfficialRecommended,
            0,
            120,
            1000,
        ),
    ];
    let focused_oon = rank_candidates(
        &oon_cands,
        &TasteProfile::default(),
        ExplorationTilt::Focused,
        now_micros(),
        2,
        &HashSet::new(),
        &HashMap::new(),
        &NegativeSkipEvidence::default(),
        &HashSet::new(),
        None,
        None,
    );
    let explore_oon = rank_candidates(
        &oon_cands,
        &TasteProfile::default(),
        ExplorationTilt::Explore,
        now_micros(),
        2,
        &HashSet::new(),
        &HashMap::new(),
        &NegativeSkipEvidence::default(),
        &HashSet::new(),
        None,
        None,
    );
    assert_eq!(
        oon_cands[focused_oon.selected[0].candidate_index].work_id,
        20
    );
    assert_eq!(
        focused_oon.selected[0].reason,
        RecommendationReasonKind::InNetworkFollow
    );
    assert_eq!(
        oon_cands[explore_oon.selected[0].candidate_index].work_id,
        21
    );

    // Exact AuthorDiversityScorer & OonScorer symmetry.
    let base = 2.0;
    let k1 = apply_author_diversity(base, 1);
    let k2 = apply_author_diversity(base, 2);
    let k20 = apply_author_diversity(base, 20);
    assert_close(k1, base * (0.75 * 0.45 + 0.25), 1e-9);
    assert!(k2 < k1);
    assert!(k20 >= base * 0.25);

    assert_close(
        apply_oon_multiplier(2.0, true, ExplorationTilt::Focused),
        2.3,
        1e-12,
    );
    assert_close(
        apply_oon_multiplier(-2.0, true, ExplorationTilt::Focused),
        -2.0 / 1.15,
        1e-12,
    );

    // Soft-dislike work TTL check (90 days inclusive, 91 days expired).
    let profile_ttl = build_taste_profile(
        &[],
        &[
            SoftDislikeEntry {
                content_type: RecommendationContentType::Illust,
                target_kind: SoftDislikeTargetKind::Work,
                target_key: "1".to_owned(),
                display_label: "kept".to_owned(),
                penalty: 1.0,
                created_at_micros: now_micros() - 90 * MICROSECONDS_PER_DAY,
            },
            SoftDislikeEntry {
                content_type: RecommendationContentType::Illust,
                target_kind: SoftDislikeTargetKind::Work,
                target_key: "2".to_owned(),
                display_label: "expired".to_owned(),
                penalty: 1.0,
                created_at_micros: now_micros() - 91 * MICROSECONDS_PER_DAY,
            },
        ],
        &[],
        now_micros(),
        None,
        None,
    );
    assert!(profile_ttl.disliked_work_ids.contains(&1));
    assert!(!profile_ttl.disliked_work_ids.contains(&2));
}

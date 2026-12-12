"""Tests for the centralized configuration module (config.Settings)."""

from __future__ import annotations

from config import Settings, get_settings, reset_settings


class TestFromEnv:
    def test_defaults(self):
        s = Settings.from_env({})
        assert s.env == "development"
        assert not s.is_production
        assert s.s3_region == "us-east-1"
        assert s.max_upload_bytes == 256 * 1024 * 1024
        assert s.job_ttl_seconds == 86400
        assert s.analysis_ttl_seconds == 86400
        assert s.cache_ttl_seconds == 300
        assert s.trust_proxy_hops == 0
        assert "http://localhost:8765" in s.allowed_origins
        assert s.data_dir  # defaults to ./data next to config.py

    def test_parses_scalars(self):
        s = Settings.from_env({
            "SCIDB_ENV": "production",
            "DATABASE_URL": "postgresql://u:p@h/db",
            "REDIS_URL": "redis://h:6379/0",
            "SCIDB_TRUST_PROXY_HOPS": "2",
            "SCIDB_MAX_UPLOAD_BYTES": "1024",
            "SCIDB_JOB_TTL_SECONDS": "60",
        })
        assert s.is_production
        assert s.database_url == "postgresql://u:p@h/db"
        assert s.redis_url == "redis://h:6379/0"
        assert s.trust_proxy_hops == 2
        assert s.max_upload_bytes == 1024
        assert s.job_ttl_seconds == 60

    def test_allowed_origins_csv(self):
        s = Settings.from_env({"SCIDB_ALLOWED_ORIGINS": "https://a.example, https://b.example ,"})
        assert s.allowed_origins == ("https://a.example", "https://b.example")

    def test_invalid_int_falls_back_to_default(self):
        s = Settings.from_env({"SCIDB_JOB_TTL_SECONDS": "not-a-number"})
        assert s.job_ttl_seconds == 86400

    def test_bool_parsing(self):
        assert Settings.from_env({"SCIDB_ALLOW_INSECURE_DEV_AUTH": "1"}).allow_insecure_dev_auth
        assert Settings.from_env({"SCIDB_ALLOW_INSECURE_DEV_AUTH": "true"}).allow_insecure_dev_auth
        assert not Settings.from_env({"SCIDB_ALLOW_INSECURE_DEV_AUTH": "0"}).allow_insecure_dev_auth
        assert not Settings.from_env({}).allow_insecure_dev_auth

    def test_oidc_configured(self):
        assert not Settings.from_env({}).oidc_configured
        assert Settings.from_env({"OIDC_JWKS_URI": "https://idp/jwks"}).oidc_configured
        assert Settings.from_env({"OIDC_INTROSPECTION_URI": "https://idp/introspect"}).oidc_configured


class TestProductionValidation:
    def test_production_requires_oidc_and_db(self):
        s = Settings.from_env({"SCIDB_ENV": "production"})
        problems = s.validate_for_production()
        assert any("OIDC" in p for p in problems)
        assert any("DATABASE_URL" in p for p in problems)

    def test_production_rejects_insecure_dev_auth(self):
        s = Settings.from_env({
            "SCIDB_ENV": "production",
            "OIDC_JWKS_URI": "https://idp/jwks",
            "DATABASE_URL": "postgresql://u:p@h/db",
            "SCIDB_ALLOW_INSECURE_DEV_AUTH": "1",
        })
        problems = s.validate_for_production()
        assert any("INSECURE" in p for p in problems)

    def test_production_rejects_wildcard_origin(self):
        s = Settings.from_env({
            "SCIDB_ENV": "production",
            "OIDC_JWKS_URI": "https://idp/jwks",
            "DATABASE_URL": "postgresql://u:p@h/db",
            "SCIDB_ALLOWED_ORIGINS": "*",
        })
        problems = s.validate_for_production()
        assert any("wildcard" in p.lower() or "'*'" in p for p in problems)

    def test_production_clean_config_passes(self, tmp_path):
        interp = tmp_path / "tkchesswiz"
        bridge = tmp_path / "tcl_bridge_real.tcl"
        stockfish = tmp_path / "stockfish"
        for p, executable in ((interp, True), (bridge, False), (stockfish, True)):
            p.write_text("#!/bin/sh\n")
            if executable:
                p.chmod(0o755)
        s = Settings.from_env({
            "SCIDB_ENV": "production",
            "OIDC_JWKS_URI": "https://idp/jwks",
            "DATABASE_URL": "postgresql://u:p@h/db",
            "SCIDB_ALLOWED_ORIGINS": "https://scidb.example.com",
            "PLAY_DATABASE_URL": "postgresql://u:p@h/db",
            "BILLING_DATABASE_URL": "postgresql://u:p@h/db",
            "TCL_INTERP": str(interp),
            "TCL_BRIDGE_PATH": str(bridge),
            "STOCKFISH_PATH": str(stockfish),
        })
        assert s.validate_for_production() == []

    def test_production_rejects_missing_binaries_and_http_stripe_urls(self, tmp_path):
        s = Settings.from_env({
            "SCIDB_ENV": "production",
            "OIDC_JWKS_URI": "https://idp/jwks",
            "DATABASE_URL": "postgresql://u:p@h/db",
            "SCIDB_ALLOWED_ORIGINS": "https://scidb.example.com",
            "PLAY_DATABASE_URL": "postgresql://u:p@h/db",
            "BILLING_DATABASE_URL": "postgresql://u:p@h/db",
            "TCL_INTERP": str(tmp_path / "missing-tkchesswiz"),
            "TCL_BRIDGE_PATH": str(tmp_path / "missing-bridge.tcl"),
            "STOCKFISH_PATH": str(tmp_path / "missing-stockfish"),
            "BILLING_ENFORCE": "1",
            "STRIPE_SECRET_KEY": "sk_test",
            "STRIPE_PRICE_ID": "price_1",
            "STRIPE_WEBHOOK_SECRET": "whsec_1",
            "STRIPE_SUCCESS_URL": "http://insecure.example/success",
            "STRIPE_CANCEL_URL": "https://app.example/cancel",
            "STRIPE_PORTAL_RETURN_URL": "https://app.example/portal",
        })
        problems = s.validate_for_production()
        assert any("TCL_INTERP" in p for p in problems)
        assert any("TCL_BRIDGE_PATH" in p for p in problems)
        assert any("STOCKFISH_PATH" in p for p in problems)
        assert any("STRIPE_SUCCESS_URL" in p and "https://" in p for p in problems)
    def test_production_requires_native_and_separate_play_billing_stores(self):
        s = Settings.from_env({
            "SCIDB_ENV": "production", "OIDC_JWKS_URI": "https://idp/jwks",
            "DATABASE_URL": "postgresql://u:p@h/db",
        })
        problems = s.validate_for_production()
        assert any("PLAY_DATABASE_URL" in p for p in problems)
        assert any("BILLING_DATABASE_URL" in p for p in problems)
        assert any("TCL_INTERP" in p for p in problems)
        assert any("TCL_BRIDGE_PATH" in p for p in problems)
        assert any("STOCKFISH_PATH" in p for p in problems)

    def test_paid_enforcement_requires_complete_stripe_config(self):
        s = Settings.from_env({"BILLING_ENFORCE": "1"})
        assert any("BILLING_ENFORCE" in p for p in s.validate_for_production())


class TestSingleton:
    def test_get_settings_caches(self, monkeypatch):
        reset_settings()
        monkeypatch.setenv("SCIDB_ENV", "production")
        s1 = get_settings()
        monkeypatch.setenv("SCIDB_ENV", "development")
        s2 = get_settings()
        assert s1 is s2
        assert s2.env == "production"  # cached from first call
        reset_settings()

    def test_reset_settings(self, monkeypatch):
        reset_settings()
        monkeypatch.setenv("SCIDB_ENV", "production")
        get_settings()
        reset_settings()
        monkeypatch.setenv("SCIDB_ENV", "development")
        assert get_settings().env == "development"
        reset_settings()

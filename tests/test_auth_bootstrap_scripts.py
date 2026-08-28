from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_parabank_bootstrap_script_contains_register_and_login_verification():
    script = (ROOT / "scripts" / "parabank_auth_bootstrap.sh").read_text(encoding="utf-8")
    assert "parabank_init_schema.java" in script
    assert "docker exec" in script
    assert "register.htm" in script
    assert "customer.firstName" in script
    assert "customer.username" in script
    assert "repeatedPassword" in script
    assert "Accounts Overview" in script
    assert "Verified ParaBank login" in script


def test_4gaboards_bootstrap_script_uses_register_and_access_token_api():
    script = (ROOT / "scripts" / "4gaboards_auth_bootstrap.sh").read_text(encoding="utf-8")
    assert "/api/register" in script
    assert "policy=true" in script
    assert "/api/access-tokens" in script
    assert "/api/users/me" in script
    assert "Verified 4gaboards login" in script


def test_realworld_bootstrap_script_verifies_login_and_can_create_account():
    script = (ROOT / "scripts" / "realworld_auth_bootstrap.sh").read_text(encoding="utf-8")
    assert "/signin" in script
    assert '/login"' in script
    assert '/checkAuth"' in script
    assert '/users"' in script
    assert "Created RealWorld account" in script
    assert "Verified RealWorld login" in script


def test_agilefant_bootstrap_script_verifies_spring_security_login():
    script = (ROOT / "scripts" / "agilefant_auth_bootstrap.sh").read_text(encoding="utf-8")
    assert "/login.jsp" in script
    assert "j_spring_security_check" in script
    assert "j_username" in script
    assert "j_password" in script
    assert "/projectPortfolio.action" in script
    assert "Verified Agilefant login" in script


def test_candidate_helpers_exist_for_parabank_and_4gaboards_bootstrap():
    assert (ROOT / "docker" / "parabank_init_schema.java").exists()
    assert (ROOT / "docker" / "4gaboards_db_init.js").exists()


def test_4gaboards_db_init_resolves_knex_from_server_package_root():
    script = (ROOT / "docker" / "4gaboards_db_init.js").read_text(encoding="utf-8")
    assert "createRequire" in script
    assert "/app/server/package.json" in script
    assert "serverRequire('knex')" in script

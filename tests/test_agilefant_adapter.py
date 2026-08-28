from pathlib import Path


def test_agilefant_candidate_compose_and_dockerfile_exist():
    root = Path(__file__).resolve().parents[1]
    compose = root / "docker" / "temac_candidates" / "agilefant_candidate_3204.yml"
    dockerfile = root / "docker" / "agilefant" / "Dockerfile"
    start_script = root / "docker" / "agilefant" / "start.sh"

    assert compose.exists()
    assert dockerfile.exists()
    assert start_script.exists()

    compose_text = compose.read_text(encoding="utf-8")
    dockerfile_text = dockerfile.read_text(encoding="utf-8")
    start_text = start_script.read_text(encoding="utf-8")

    assert "mysql:5.7" in compose_text
    assert "agentoccam-agilefant-candidate-3204" in compose_text
    assert "3211:6969" in compose_text
    assert "http://localhost:8080/agilefant/login.jsp" in compose_text
    assert "agentoccam/agilefant:3.5.4-coverage" in compose_text

    assert "agilefant.war" in dockerfile_text
    assert "jacoco-agent.jar" in dockerfile_text
    assert "jacococli.jar" in dockerfile_text
    assert "jdbc:mysql://agilefant-db:3306/agilefant" in dockerfile_text
    assert "agilefant.url=http://localhost:3204/agilefant" in dockerfile_text

    assert "Waiting for MySQL" in start_text
    assert "python3 /usr/local/CoverageServer/app.py" in start_text
    assert "catalina.sh run" in start_text

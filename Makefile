.PHONY: up-multicloud test-multicloud up down test logs diagrams lint
up:       ## Start the live lab (DNS, PKI, Identity, Logging, spoke app)
	docker compose -f lab/docker-compose.yml up -d
	@echo "Waiting for services..." && sleep 45
	@echo "Grafana http://localhost:3000 (SSO: alice/alice-pass) | Keycloak http://localhost:8081 | Vault http://localhost:8200 (token: root)"
up-multicloud: ## Lab + second cloud (own DNS authority + sovereign CA) + Salesforce feed
	docker compose -f lab/docker-compose.yml -f lab/docker-compose.multicloud.yml up -d
	@sleep 50
test-multicloud: ## Cross-cloud DNS federation, trust-domain separation, SaaS feed
	./lab/scripts/smoke-test.sh && ./lab/scripts/multicloud-test.sh
test:     ## Run end-to-end smoke tests
	./lab/scripts/smoke-test.sh
logs:
	docker compose -f lab/docker-compose.yml logs -f --tail=50
down:
	docker compose -f lab/docker-compose.yml -f lab/docker-compose.multicloud.yml down -v
diagrams: ## Render Mermaid to SVG (needs node)
	npx -y @mermaid-js/mermaid-cli -i docs/ARCHITECTURE.md -o docs/rendered/arch.md
lint:
	docker compose -f lab/docker-compose.yml config -q
	for d in terraform/*-hub; do (cd $$d && terraform fmt -check -recursive && terraform init -backend=false && terraform validate) || exit 1; done

# deploy-kit – alle Werkzeuge lokal nach .venv/ und .tools/, feste Versionen mit Prüfsumme.

TOOLS := .tools
PY    := .venv/bin/python

GH_VER := 2.107.0
GH_SHA := 3ff57ee1d323cf8ccb836f8fa4e59b9490aec0ebf596478e90f2ddd796bbb270
AL_VER := 1.7.12
AL_SHA := 8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8
SC_VER := 0.12.0
SC_SHA := 28827970d4166f58329182a0593f506ea54b40e34f18414ff43392baff9dc754

GH := $(TOOLS)/gh-$(GH_VER)/bin/gh
AL := $(TOOLS)/actionlint-$(AL_VER)/actionlint
SC := $(TOOLS)/shellcheck-$(SC_VER)/shellcheck

.PHONY: help test lint secrets clean

## help: Ziele anzeigen
help:
	@sed -n 's/^## /  make /p' $(MAKEFILE_LIST)

## test: Workflows und Skripte prüfen, Skript-Schritte gegen nachgestellte Server laufen lassen
test: lint .venv/.installed
	$(PY) tests/test_kit.py

## lint: actionlint und shellcheck
lint: $(AL) $(SC)
	$(AL) -shellcheck $(SC) .github/workflows/*.yml
	@# Die ci.yml, die die Vorlage aufruft, ist die des Projekts, nicht die des Kits.
	$(AL) -shellcheck $(SC) -ignore 'workflow_call" event trigger is not found' vorlage/deploy.yml
	$(SC) tools/*.sh

## secrets: Zugangsdaten eines Projekts setzen – REPO=<konto>/<projekt> ENV=staging|prod
secrets: $(GH)
	@GH=$(GH) GH_CONFIG_DIR=$(TOOLS)/gh-config tools/set-secrets.sh "$(REPO)" "$(ENV)"

## clean: Umgebung und Werkzeuge entfernen
clean:
	rm -rf .venv $(TOOLS)

.venv/.installed: requirements-dev.txt
	python3 -m venv .venv
	.venv/bin/pip install -q -r requirements-dev.txt
	@touch $@

# $(call fetch,URL,Prüfsumme,Zielordner,tar-Optionen) – entpackt wird nur bei passender Prüfsumme.
define fetch
	@mkdir -p $(TOOLS)/dl $(3)
	@curl -fsSL --proto '=https' -o $(TOOLS)/dl/$(notdir $(1)) $(1)
	@echo "$(2)  $(TOOLS)/dl/$(notdir $(1))" | sha256sum -c --quiet
	@tar -xf $(TOOLS)/dl/$(notdir $(1)) -C $(3) $(4)
	@touch $@
endef

$(GH):
	$(call fetch,https://github.com/cli/cli/releases/download/v$(GH_VER)/gh_$(GH_VER)_linux_amd64.tar.gz,$(GH_SHA),$(TOOLS)/gh-$(GH_VER),--strip-components=1)

$(AL):
	$(call fetch,https://github.com/rhysd/actionlint/releases/download/v$(AL_VER)/actionlint_$(AL_VER)_linux_amd64.tar.gz,$(AL_SHA),$(dir $(AL)),)

$(SC):
	$(call fetch,https://github.com/koalaman/shellcheck/releases/download/v$(SC_VER)/shellcheck-v$(SC_VER).linux.x86_64.tar.xz,$(SC_SHA),$(dir $(SC)),--strip-components=1)

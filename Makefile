PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin
DATADIR ?= $(PREFIX)/share/aitainer
MANDIR ?= $(PREFIX)/share/man
COMPDIR ?= $(PREFIX)/share/bash-completion/completions

CMDS := aitainer aitainer-build aitainer-clean aitainer-config aitainer-copy \
        aitainer-credentials aitainer-enter aitainer-exec aitainer-home \
        aitainer-init aitainer-run aitainer-status
MAN1 := aitainer.1 aitainer-build.1 aitainer-clean.1 aitainer-config.1 \
        aitainer-copy.1 aitainer-credentials.1 aitainer-enter.1 aitainer-exec.1 \
        aitainer-home.1 aitainer-init.1 aitainer-run.1 aitainer-status.1
MAN5 := aitainer-config.json.5

install:
	@for c in $(CMDS); do install -Dm755 src/$$c $(DESTDIR)$(BINDIR)/$$c; done
	install -Dm644 src/aitainer-common.sh $(DESTDIR)$(BINDIR)/aitainer-common.sh
	install -Dm644 defaults/config.json $(DESTDIR)$(DATADIR)/config.json
	install -Dm644 Dockerfile $(DESTDIR)$(DATADIR)/Dockerfile
	install -Dm644 completions/aitainer.bash $(DESTDIR)$(COMPDIR)/aitainer
	@for m in $(MAN1); do install -Dm644 Documentation/$$m $(DESTDIR)$(MANDIR)/man1/$$m; done
	@for m in $(MAN5); do install -Dm644 Documentation/$$m $(DESTDIR)$(MANDIR)/man5/$$m; done

uninstall:
	@for c in $(CMDS) aitainer-common.sh; do rm -f $(DESTDIR)$(BINDIR)/$$c; done
	rm -f $(DESTDIR)$(DATADIR)/config.json $(DESTDIR)$(DATADIR)/Dockerfile
	rmdir $(DESTDIR)$(DATADIR) 2>/dev/null || true
	rm -f $(DESTDIR)$(COMPDIR)/aitainer
	@for m in $(MAN1); do rm -f $(DESTDIR)$(MANDIR)/man1/$$m; done
	@for m in $(MAN5); do rm -f $(DESTDIR)$(MANDIR)/man5/$$m; done

check:
	@fail=0; \
	for f in src/* completions/*.bash tests/*.sh; do bash -n "$$f" || fail=1; done; \
	if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -x src/* tests/*.sh || fail=1; \
	else \
		echo "shellcheck not found, skipped"; \
	fi; \
	exit $$fail

test:
	@tests/run.sh

.PHONY: install uninstall check test

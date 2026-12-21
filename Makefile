# droplet-kit -- see README.md
.POSIX:
.PHONY: help test lint unit integration cloud-init doctor

help:
	@echo "make test         run the full test suite (lint + unit + integration)"
	@echo "make lint         bash -n and shellcheck only"
	@echo "make unit         unit tests only"
	@echo "make integration  integration tests only (stubbed doctl/gh/ssh)"
	@echo "make cloud-init   print the rendered cloud-init user-data"
	@echo "make doctor       check local prerequisites and configuration"

test:
	@bin/test.sh

lint:
	@bin/test.sh --lint

unit:
	@bin/test.sh --unit

integration:
	@bin/test.sh --integration

cloud-init:
	@bin/spinup-droplet.sh --print-cloud-init

doctor:
	@bin/doctor.sh

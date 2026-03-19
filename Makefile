# Mute all `make` specific output. Comment this out to get some debug information.
.SILENT:
MAKEFLAGS += --no-print-directory
SHELL=/bin/bash
EXEC_SHELL=/bin/bash
# if there is a file or folder with the name of the target, add to the phony list:
#.PHONY:
## SECONDEXPANSION is needed to be able to resolve `psr4: .docker-wrap-$$@` to `psr4: .docker-wrap-psr4`
#.SECONDEXPANSION:

# Load .env if it exists
ifneq (,$(wildcard .env))
	include .env
	export
endif

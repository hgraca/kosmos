# EXTRA

- Do not change existing files locations
- do not rename docker compose services, networks nor volumes
- do not create links in the root folder to files in the nested folders
- when you learn something new, or you are given a new rule to follow, add it to the LEARNED.md file
- when new functionality is added that requires manual setup steps, document it in the README.md
- when possible, reuse existing docker compose services, for example if a postgres db is needed by a service, it should use the existing db service
- when we run `make up`, at the end, it must open all kosmos hostnames
- these are the commands you are allowed to run automatically without needing to ask permission:
  - make test

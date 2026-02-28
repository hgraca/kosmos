ui = true
disable_mlock = true

api_addr = "https://openbao.kosmos.local"
cluster_addr = "https://openbao:8201"

listener "tcp" {
  address = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"
  tls_disable = true
}

storage "postgresql" {
  table = "openbao_kv_store"
  ha_table = "openbao_ha_locks"
  max_parallel = "128"
  ha_enabled = "true"
}

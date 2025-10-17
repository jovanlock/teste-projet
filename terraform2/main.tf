# main.tf - Véritable Infrastructure as Code avec provider Docker
# Blog App MERN Stack

terraform {
  required_version = ">= 1.0"
  
  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 3.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

# Provider Docker - Connexion au daemon Docker
provider "docker" {
  host = "unix:///var/run/docker.sock"
}

# Variables
variable "project_name" {
  description = "Nom du projet"
  type        = string
  default     = "blog-app"
}

variable "frontend_port" {
  description = "Port externe du frontend"
  type        = number
  default     = 3000
}

variable "backend_port" {
  description = "Port externe du backend"
  type        = number
  default     = 5001
}

variable "mongodb_port" {
  description = "Port externe de MongoDB"
  type        = number
  default     = 27017
}

variable "app_path" {
  description = "Chemin du code source de l'application"
  type        = string
  default     = "/home/jo/Blog-App-using-MERN-stack"
}

# Générer des secrets sécurisés
resource "random_password" "jwt_secret" {
  length  = 64
  special = false
}

resource "random_password" "mongo_root_password" {
  length  = 32
  special = true
}

# ====================================
# INFRASTRUCTURE RÉSEAU
# ====================================

# Réseau Docker pour isoler l'application
resource "docker_network" "app_network" {
  name   = "${var.project_name}_network"
  driver = "bridge"
  
  ipam_config {
    subnet  = "172.28.0.0/16"
    gateway = "172.28.0.1"
  }
}

# ====================================
# INFRASTRUCTURE STOCKAGE
# ====================================

# Volume persistant pour MongoDB
resource "docker_volume" "mongo_data" {
  name = "${var.project_name}_mongo_data"
}

# Volume pour les logs du backend
resource "docker_volume" "backend_logs" {
  name = "${var.project_name}_backend_logs"
}

# ====================================
# INFRASTRUCTURE BASE DE DONNÉES
# ====================================

# Image MongoDB
resource "docker_image" "mongo" {
  name         = "mongo:latest"
  keep_locally = false
}

# Conteneur MongoDB
resource "docker_container" "mongo" {
  name  = "${var.project_name}-mongo"
  image = docker_image.mongo.image_id
  
  # Redémarrage automatique
  restart = "unless-stopped"
  
  # Configuration réseau
  networks_advanced {
    name = docker_network.app_network.name
    aliases = ["mongo"]
  }
  
  # Ports exposés
  ports {
    internal = 27017
    external = var.mongodb_port
    ip       = "0.0.0.0"
  }
  
  # Variables d'environnement
  env = [
    "MONGO_INITDB_DATABASE=BlogApp"
  ]
  
  # Volumes - Données persistantes
  volumes {
    volume_name    = docker_volume.mongo_data.name
    container_path = "/data/db"
  }
  
  # Health check
  healthcheck {
    test     = ["CMD", "mongosh", "--eval", "db.adminCommand('ping')"]
    interval = "10s"
    timeout  = "5s"
    retries  = 5
  }
}

# ====================================
# INFRASTRUCTURE BACKEND
# ====================================

# Build de l'image Backend
resource "docker_image" "backend" {
  name = "${var.project_name}-backend:latest"
  
  build {
    context    = "${var.app_path}/server"
    dockerfile = "Dockerfile"
    tag        = ["${var.project_name}-backend:latest"]
    no_cache   = false
  }
  
  # Rebuild si le Dockerfile ou le code change
  triggers = {
    dockerfile_hash = filesha256("${var.app_path}/server/Dockerfile")
    dir_sha1       = sha1(join("", [
      for f in fileset("${var.app_path}/server", "**") : 
      fileexists("${var.app_path}/server/${f}") ? filesha256("${var.app_path}/server/${f}") : ""
    ]))
  }
}

# Conteneur Backend (Node.js + Express)
resource "docker_container" "backend" {
  name  = "${var.project_name}-backend"
  image = docker_image.backend.image_id
  
  restart = "unless-stopped"
  
  # Configuration réseau
  networks_advanced {
    name = docker_network.app_network.name
    aliases = ["server", "backend"]
  }
  
  # Ports exposés
  ports {
    internal = 5001
    external = var.backend_port
    ip       = "0.0.0.0"
  }
  
  # Variables d'environnement
  env = [
    "NODE_ENV=production",
    "PORT=5001",
    "MONGO_URI=mongodb://mongo:27017/BlogApp",
    "JWT_SECRET=${random_password.jwt_secret.result}"
  ]
  
  # Volumes pour les logs
  volumes {
    volume_name    = docker_volume.backend_logs.name
    container_path = "/app/logs"
  }
  
  # Attendre que MongoDB soit prêt
  depends_on = [
    docker_container.mongo
  ]
  
  # Health check
  healthcheck {
    test     = ["CMD", "curl", "-f", "http://localhost:5001/health", "||", "exit", "1"]
    interval = "30s"
    timeout  = "10s"
    retries  = 3
  }
}

# ====================================
# INFRASTRUCTURE FRONTEND
# ====================================

# Build de l'image Frontend
resource "docker_image" "frontend" {
  name = "${var.project_name}-frontend:latest"
  
  build {
    context    = "${var.app_path}/client"
    dockerfile = "Dockerfile"
    tag        = ["${var.project_name}-frontend:latest"]
    no_cache   = false
    
    # Arguments de build
    build_args = {
      REACT_APP_API_URL = "http://192.168.56.17:${var.backend_port}"
    }
  }
  
  # Rebuild si le Dockerfile ou le code change
  triggers = {
    dockerfile_hash = filesha256("${var.app_path}/client/Dockerfile")
    dir_sha1       = sha1(join("", [
      for f in fileset("${var.app_path}/client", "**") : 
      fileexists("${var.app_path}/client/${f}") ? filesha256("${var.app_path}/client/${f}") : ""
    ]))
  }
}

# Conteneur Frontend (React + Nginx)
resource "docker_container" "frontend" {
  name  = "${var.project_name}-frontend"
  image = docker_image.frontend.image_id
  
  restart = "unless-stopped"
  
  # Configuration réseau
  networks_advanced {
    name = docker_network.app_network.name
    aliases = ["client", "frontend"]
  }
  
  # Ports exposés
  ports {
    internal = 80
    external = var.frontend_port
    ip       = "0.0.0.0"
  }
  
  # Variables d'environnement
  env = [
    "REACT_APP_API_URL=http://192.168.56.17:${var.backend_port}"
  ]
  
  # Attendre que le backend soit prêt
  depends_on = [
    docker_container.backend
  ]
  
  # Health check
  healthcheck {
    test     = ["CMD", "wget", "--quiet", "--tries=1", "--spider", "http://localhost:80", "||", "exit", "1"]
    interval = "30s"
    timeout  = "10s"
    retries  = 3
  }
}

# ====================================
# OUTPUTS
# ====================================

output "deployment_summary" {
  description = "Résumé du déploiement"
  value = <<-EOT
  
  ═══════════════════════════════════════════════════════════════
  ✨ Infrastructure Blog App déployée avec succès !
  ═══════════════════════════════════════════════════════════════
  
  🌐 URLs d'accès :
     Frontend:    http://192.168.56.17:${var.frontend_port}
     Backend:     http://192.168.56.17:${var.backend_port}
     MongoDB:     mongodb://192.168.56.17:${var.mongodb_port}/BlogApp
  
  📦 Conteneurs déployés :
     ✅ ${docker_container.frontend.name} (${docker_container.frontend.id})
     ✅ ${docker_container.backend.name} (${docker_container.backend.id})
     ✅ ${docker_container.mongo.name} (${docker_container.mongo.id})
  
  🔌 Réseau :
     Name: ${docker_network.app_network.name}
     ID:   ${docker_network.app_network.id}
  
  💾 Volumes :
     MongoDB Data:   ${docker_volume.mongo_data.name}
     Backend Logs:   ${docker_volume.backend_logs.name}
  
  🔐 Secrets (sensibles) :
     JWT Secret:     terraform output -raw jwt_secret
  
  🔧 Commandes utiles :
     État Terraform:     terraform show
     Plan changements:   terraform plan
     Appliquer:          terraform apply
     Détruire:           terraform destroy
     
     Logs Frontend:      docker logs -f ${docker_container.frontend.name}
     Logs Backend:       docker logs -f ${docker_container.backend.name}
     Logs MongoDB:       docker logs -f ${docker_container.mongo.name}
     
     Inspection:         docker inspect ${docker_container.backend.name}
  
  ═══════════════════════════════════════════════════════════════
  
  EOT
}

output "container_ids" {
  description = "IDs des conteneurs déployés"
  value = {
    frontend = docker_container.frontend.id
    backend  = docker_container.backend.id
    mongo    = docker_container.mongo.id
  }
}

output "network_info" {
  description = "Informations réseau"
  value = {
    network_id   = docker_network.app_network.id
    network_name = docker_network.app_network.name
    driver	 = docker_network.app_network.driver
  }
}

output "volumes_info" {
  description = "Informations sur les volumes"
  value = {
    mongo_data_volume = docker_volume.mongo_data.name
    backend_logs      = docker_volume.backend_logs.name
  }
}

output "access_urls" {
  description = "URLs d'accès à l'application"
  value = {
    frontend = "http://192.168.56.17:${var.frontend_port}"
    backend  = "http://192.168.56.17:${var.backend_port}"
    mongodb  = "mongodb://192.168.56.17:${var.mongodb_port}/BlogApp"
  }
}

output "jwt_secret" {
  description = "JWT Secret généré (sensible)"
  value       = random_password.jwt_secret.result
  sensitive   = true
}

output "health_status" {
  description = "Statut de santé des conteneurs"
  value = {
    frontend_health = docker_container.frontend.healthcheck
    backend_health  = docker_container.backend.healthcheck
    mongo_health    = docker_container.mongo.healthcheck
  }
}

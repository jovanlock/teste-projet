terraform {
  required_version = ">= 1.0"
  
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

# Variables
variable "project_path" {
  description = "Chemin absolu du projet"
  type        = string
  default     = "/home/jo/Blog-App-using-MERN-stack"
}

variable "frontend_port" {
  description = "Port du frontend"
  type        = number
  default     = 3000
}

variable "backend_port" {
  description = "Port du backend"
  type        = number
  default     = 5001
}

variable "mongodb_port" {
  description = "Port de MongoDB"
  type        = number
  default     = 27017
}

variable "enable_firewall" {
  description = "Activer la configuration du pare-feu"
  type        = bool
  default     = false
}

# Générer un secret JWT aléatoire
resource "random_password" "jwt_secret" {
  length  = 64
  special = false
}

# 1. Vérifier et installer Docker si nécessaire
resource "null_resource" "install_docker" {
  provisioner "local-exec" {
    command = <<-EOT
      #!/bin/bash
      set -e
      
      echo "════════════════════════════════════════"
      echo "🔍 Vérification de Docker..."
      echo "════════════════════════════════════════"
      
      if ! command -v docker &> /dev/null; then
        echo "❌ Docker n'est pas installé"
        echo "📦 Installation de Docker..."
        curl -fsSL https://get.docker.com -o get-docker.sh
        sudo sh get-docker.sh
        sudo usermod -aG docker $USER
        rm -f get-docker.sh
        echo "✅ Docker installé"
        echo "⚠️  Vous devrez peut-être vous reconnecter pour que les permissions prennent effet"
      else
        echo "✅ Docker est installé: $(docker --version)"
      fi
      
      if ! command -v docker-compose &> /dev/null; then
        echo "❌ Docker Compose n'est pas installé"
        echo "📦 Installation de Docker Compose..."
        sudo curl -L "https://github.com/docker/compose/releases/latest/download/docker-compose-$(uname -s)-$(uname -m)" -o /usr/local/bin/docker-compose
        sudo chmod +x /usr/local/bin/docker-compose
        echo "✅ Docker Compose installé: $(docker-compose --version)"
      else
        echo "✅ Docker Compose est installé: $(docker-compose --version)"
      fi
      
      echo ""
    EOT
    
    interpreter = ["/bin/bash", "-c"]
  }
}

# 2. Créer le fichier .env pour le serveur
resource "null_resource" "create_env_file" {
  provisioner "local-exec" {
    command = <<-EOT
      #!/bin/bash
      set -e
      
      cd ${var.project_path}
      
      echo "════════════════════════════════════════"
      echo "📝 Configuration de l'environnement..."
      echo "════════════════════════════════════════"
      
      if [ ! -f "server/.env" ]; then
        echo "Création de server/.env..."
        cat > server/.env << 'ENVFILE'
NODE_ENV=production
PORT=5001
MONGO_URI=mongodb://mongo:27017/BlogApp
JWT_SECRET=${random_password.jwt_secret.result}
ENVFILE
        echo "✅ Fichier server/.env créé"
      else
        echo "✅ Fichier server/.env existe déjà"
      fi
      
      echo ""
    EOT
    
    interpreter = ["/bin/bash", "-c"]
  }

  depends_on = [null_resource.install_docker]
}

# 3. Nettoyer les anciens conteneurs et volumes
resource "null_resource" "cleanup_containers" {
  provisioner "local-exec" {
    command = <<-EOT
      #!/bin/bash
      
      cd ${var.project_path}
      
      echo "════════════════════════════════════════"
      echo "🧹 Nettoyage des anciens conteneurs..."
      echo "════════════════════════════════════════"
      
      docker-compose down 2>/dev/null || true
      
      echo "✅ Nettoyage terminé"
      echo ""
    EOT
    
    interpreter = ["/bin/bash", "-c"]
  }

  depends_on = [null_resource.create_env_file]

  triggers = {
    always_run = timestamp()
  }
}

# 4. Build des images Docker
resource "null_resource" "build_images" {
  provisioner "local-exec" {
    command = <<-EOT
      #!/bin/bash
      set -e
      
      cd ${var.project_path}
      
      echo "════════════════════════════════════════"
      echo "🐳 Build des images Docker..."
      echo "════════════════════════════════════════"
      
      docker-compose build --no-cache
      
      echo "✅ Images buildées avec succès"
      echo ""
    EOT
    
    interpreter = ["/bin/bash", "-c"]
  }

  depends_on = [null_resource.cleanup_containers]

  triggers = {
    dockerfile_client = filesha1("${var.project_path}/client/Dockerfile")
    dockerfile_server = filesha1("${var.project_path}/server/Dockerfile")
    compose_file      = filesha1("${var.project_path}/docker-compose.yml")
  }
}

# 5. Démarrer l'application
resource "null_resource" "start_application" {
  provisioner "local-exec" {
    command = <<-EOT
      #!/bin/bash
      set -e
      
      cd ${var.project_path}
      
      echo "════════════════════════════════════════"
      echo "🚀 Démarrage de l'application..."
      echo "════════════════════════════════════════"
      
      docker-compose up -d
      
      echo "✅ Conteneurs démarrés"
      echo ""
      echo "⏳ Attente du démarrage des services (25 secondes)..."
      sleep 25
      
      echo ""
      echo "📊 Statut des conteneurs:"
      docker-compose ps
      echo ""
    EOT
    
    interpreter = ["/bin/bash", "-c"]
  }

  depends_on = [null_resource.build_images]
}

# 6. Configurer le pare-feu (optionnel)
resource "null_resource" "configure_firewall" {
  count = var.enable_firewall ? 1 : 0

  provisioner "local-exec" {
    command = <<-EOT
      #!/bin/bash
      
      echo "════════════════════════════════════════"
      echo "🔒 Configuration du pare-feu..."
      echo "════════════════════════════════════════"
      
      if command -v ufw &> /dev/null; then
        sudo ufw allow ${var.frontend_port}/tcp comment "Blog App Frontend" || true
        sudo ufw allow ${var.backend_port}/tcp comment "Blog App Backend" || true
        sudo ufw allow 22/tcp comment "SSH" || true
        sudo ufw --force enable 2>/dev/null || true
        echo "✅ Pare-feu configuré"
      else
        echo "⚠️  UFW non disponible, pare-feu non configuré"
      fi
      
      echo ""
    EOT
    
    interpreter = ["/bin/bash", "-c"]
  }

  depends_on = [null_resource.start_application]
}

# 7. Vérification de santé des services
resource "null_resource" "health_check" {
  provisioner "local-exec" {
    command = <<-EOT
      #!/bin/bash
      
      cd ${var.project_path}
      
      echo "════════════════════════════════════════"
      echo "🏥 Vérification de la santé des services..."
      echo "════════════════════════════════════════"
      
      sleep 5
      
      # Vérifier MongoDB
      if docker-compose exec -T mongo mongosh --quiet --eval "db.adminCommand('ping').ok" 2>/dev/null | grep -q "1"; then
        echo "✅ MongoDB: Opérationnel"
      else
        echo "⏳ MongoDB: Démarrage en cours..."
      fi
      
      # Vérifier Backend
      if curl -f -s http://localhost:${var.backend_port} > /dev/null 2>&1; then
        echo "✅ Backend: Opérationnel (port ${var.backend_port})"
      else
        echo "⏳ Backend: Démarrage en cours (port ${var.backend_port})"
      fi
      
      # Vérifier Frontend
      if curl -f -s http://localhost:${var.frontend_port} > /dev/null 2>&1; then
        echo "✅ Frontend: Opérationnel (port ${var.frontend_port})"
      else
        echo "⏳ Frontend: Démarrage en cours (port ${var.frontend_port})"
      fi
      
      echo ""
      echo "💡 Astuce: Si des services ne sont pas prêts, attendez 30 secondes et vérifiez les logs:"
      echo "   cd ${var.project_path} && docker-compose logs -f"
      echo ""
    EOT
    
    interpreter = ["/bin/bash", "-c"]
  }

  depends_on = [null_resource.start_application]
}

# Outputs
output "deployment_complete" {
  description = "Message de déploiement réussi"
  value = <<-EOT

  ════════════════════════════════════════════════════════════════
  ✨ Blog App déployée avec succès via Terraform!
  ════════════════════════════════════════════════════════════════
  
  📍 Informations d'accès:
     Frontend (React):    http://localhost:${var.frontend_port}
     Backend (Node.js):   http://localhost:${var.backend_port}
     MongoDB:             mongodb://localhost:${var.mongodb_port}/BlogApp
  
  📁 Projet: ${var.project_path}
  
  🔧 Commandes de gestion Docker Compose:
     Logs temps réel:     cd ${var.project_path} && docker-compose logs -f
     Logs backend:        cd ${var.project_path} && docker-compose logs -f server
     Logs frontend:       cd ${var.project_path} && docker-compose logs -f client
     Logs MongoDB:        cd ${var.project_path} && docker-compose logs -f mongo
     
     Statut:              cd ${var.project_path} && docker-compose ps
     Redémarrer:          cd ${var.project_path} && docker-compose restart
     Arrêter:             cd ${var.project_path} && docker-compose down
     Rebuild:             cd ${var.project_path} && docker-compose up -d --build
  
  🔄 Commandes Terraform:
     Redéployer:          terraform apply
     Voir les outputs:    terraform output
     Voir le JWT secret:  terraform output jwt_secret
     Détruire:            terraform destroy
  
  ════════════════════════════════════════════════════════════════
  
  EOT
  
  depends_on = [null_resource.health_check]
}

output "access_urls" {
  description = "URLs d'accès à l'application"
  value = {
    frontend = "http://localhost:${var.frontend_port}"
    backend  = "http://localhost:${var.backend_port}"
    mongodb  = "mongodb://localhost:${var.mongodb_port}/BlogApp"
  }
}

output "jwt_secret" {
  description = "JWT Secret généré (sensible)"
  value       = random_password.jwt_secret.result
  sensitive   = true
}

output "project_path" {
  description = "Chemin du projet"
  value       = var.project_path
}

output "management_commands" {
  description = "Commandes de gestion utiles"
  value = {
    logs           = "cd ${var.project_path} && docker-compose logs -f"
    status         = "cd ${var.project_path} && docker-compose ps"
    restart        = "cd ${var.project_path} && docker-compose restart"
    stop           = "cd ${var.project_path} && docker-compose down"
    start          = "cd ${var.project_path} && docker-compose up -d"
    rebuild        = "cd ${var.project_path} && docker-compose up -d --build"
    view_jwt       = "terraform output jwt_secret"
  }
}

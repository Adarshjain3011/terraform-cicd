# ==================================================
# STAGE 1: CORE NETWORKING (PDF Steps 01 - 04)
# ==================================================
# How to read a Terraform resource block:
#   resource "<RESOURCE_TYPE>" "<LOCAL_NAME>" { ... }
# - <RESOURCE_TYPE> tells Terraform WHICH AWS service/thing to create (e.g., aws_vpc).
# - <LOCAL_NAME> is just a nickname inside this code (e.g., lab) so other blocks can
#   refer to it later using: aws_vpc.lab.id
# - The "tags = { Name = "..." }" inside the block is the actual name shown in AWS Console.


# --------------------------------------------------
# 1. TERRAFORM & AWS PROVIDER CONFIGURATION
# --------------------------------------------------
# The "terraform" block sets rules for Terraform itself and downloads the AWS plugin.
terraform {
  # Minimum Terraform CLI version allowed to run this code
  required_version = ">= 1.9.0"

  # Tells Terraform we want the official AWS provider from HashiCorp
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0" # Any 6.x version (e.g., 6.74.0)
    }
  }
}

# The "provider" block configures our connection to AWS (like choosing the region in Console).
provider "aws" {
  region = var.aws_region # Reads the value from the "aws_region" variable below
}


# --------------------------------------------------
# 2. INPUT VARIABLES (Reusable Settings)
# --------------------------------------------------
# Variables let us avoid hardcoding values everywhere. If you change "default" here,
# every resource using var.<name> updates automatically.

variable "aws_region" {
  description = "AWS region where all resources will be created (Mumbai = ap-south-1)"
  type        = string
  default     = "ap-south-1"
}

variable "vpc_cidr" {
  description = "Main IPv4 address range for the whole VPC (65,536 IP addresses)"
  type        = string
  default     = "10.0.0.0/16"
}

variable "instance_type" {
  description = "EC2 machine size (t3.micro is low-cost and fits the lab)"
  type        = string
  default     = "t3.micro"
}

variable "key_name" {
  description = "Name of your EXISTING EC2 SSH key pair in AWS (must already exist in ap-south-1)"
  type        = string
  default     = "visihq-dev"
}

variable "ssh_allowed_cidr" {
  description = "IP range allowed to SSH into EC2. Use 'YOUR_IP/32' for better security, or '0.0.0.0/0' for quick testing."
  type        = string
  default     = "0.0.0.0/0"
}

variable "db_password" {
  description = "Master password for RDS PostgreSQL (min 8 chars; cannot contain '/', '@', '\"', or spaces). Terraform prompts for this securely."
  type        = string
  sensitive   = true # Hides the password in terminal plan/apply output
}


# --------------------------------------------------
# 3. CUSTOM VPC (PDF Step 01)
# --------------------------------------------------
# A VPC (Virtual Private Cloud) is your own isolated private network inside AWS.
resource "aws_vpc" "lab" {
  cidr_block = var.vpc_cidr # Uses "10.0.0.0/16" from the variable above

  # Lets resources inside the VPC resolve AWS domain names (like RDS endpoints)
  enable_dns_support = true

  # Gives EC2 instances and RDS databases readable DNS hostnames instead of just IPs
  enable_dns_hostnames = true

  tags = {
    Name = "test-vpc" # Name shown in AWS VPC Console
  }
}


# --------------------------------------------------
# 4. THREE SUBNETS ACROSS THREE AVAILABILITY ZONES (PDF Step 02)
# --------------------------------------------------
# Subnets divide your VPC into smaller IP blocks. Each subnet lives in ONE Availability Zone (AZ).
# Note: Naming a subnet "public" does NOT make it public—its route table (Section 6) does!

# Public subnet (AZ a) -> Will hold our web server EC2 instance
resource "aws_subnet" "public" {
  # Putting "aws_vpc.lab.id" here tells Terraform: "Create the VPC first, then put this subnet inside it."
  vpc_id = aws_vpc.lab.id

  # Smaller IP range inside 10.0.0.0/16 (256 total IPs, 251 usable by AWS)
  cidr_block = "10.0.1.0/24"

  # Joins var.aws_region ("ap-south-1") + "a" -> "ap-south-1a"
  availability_zone = "${var.aws_region}a"

  # Automatically gives any EC2 launched here a public IPv4 address (avoids the Step 07 missing-IP issue)
  map_public_ip_on_launch = true

  tags = {
    Name = "public-subnet"
  }
}

# Private DB subnet 1 (AZ b) -> First allowed location for RDS PostgreSQL
resource "aws_subnet" "private_db_b" {
  vpc_id            = aws_vpc.lab.id
  cidr_block        = "10.0.2.0/24"
  availability_zone = "${var.aws_region}b"
  # Notice map_public_ip_on_launch is omitted (defaults to false) because databases stay private

  tags = {
    Name = "private-db-subnet-b"
  }
}

# Private DB subnet 2 (AZ c) -> Second allowed location for RDS PostgreSQL
# Why two private subnets if RDS is Single-AZ? AWS requires an RDS DB Subnet Group to span at least 2 AZs.
resource "aws_subnet" "private_db_c" {
  vpc_id            = aws_vpc.lab.id
  cidr_block        = "10.0.3.0/24"
  availability_zone = "${var.aws_region}c"

  tags = {
    Name = "private-db-subnet-1c"
  }
}


# --------------------------------------------------
# 5. INTERNET GATEWAY (PDF Step 03)
# --------------------------------------------------
# An Internet Gateway (IGW) is the door between your VPC and the public internet.
# Without an IGW, no traffic can enter from or leave to the internet.
resource "aws_internet_gateway" "lab" {
  # Attaches this Internet Gateway directly to our custom VPC
  vpc_id = aws_vpc.lab.id

  tags = {
    Name = "lab-igw"
  }
}


# --------------------------------------------------
# 6. PUBLIC ROUTE TABLE & ASSOCIATION (PDF Step 04A)
# --------------------------------------------------
# A route table holds rules ("traffic for X goes to Y").
# Every VPC route table automatically gets a "local" rule (10.0.0.0/16 -> local) so subnets can talk to each other.

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.lab.id

  # "0.0.0.0/0" means "any IP outside our VPC (the internet)".
  # Sending it to our Internet Gateway makes any attached subnet a PUBLIC subnet.
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.lab.id
  }

  tags = {
    Name = "public-route-table"
  }
}

# Connects ONLY the public subnet to the public route table.
# (Database subnets are NOT connected here so they stay unreachable from the internet.)
resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}


# --------------------------------------------------
# 7. PRIVATE DB ROUTE TABLE & ASSOCIATIONS (PDF Step 04B)
# --------------------------------------------------
# This route table has NO internet route—only the automatic local VPC route (10.0.0.0/16 -> local).
# That means EC2 in the public subnet CAN reach RDS privately, while the internet CANNOT.
resource "aws_route_table" "private_db" {
  vpc_id = aws_vpc.lab.id

  tags = {
    Name = "private-db-route-table"
  }
}

# Attach private DB subnet B to the private route table
resource "aws_route_table_association" "private_db_b" {
  subnet_id      = aws_subnet.private_db_b.id
  route_table_id = aws_route_table.private_db.id
}

# Attach private DB subnet C to the private route table
resource "aws_route_table_association" "private_db_c" {
  subnet_id      = aws_subnet.private_db_c.id
  route_table_id = aws_route_table.private_db.id
}


# ==================================================
# STAGE 2: SECURITY GROUP & UBUNTU EC2 WEB SERVER
# ==================================================


# --------------------------------------------------
# 8. EC2 SECURITY GROUP (Virtual Firewall)
# --------------------------------------------------
# A Security Group controls what traffic can enter (ingress) and leave (egress) our EC2 instance.
# Security groups always live inside a specific VPC (here: aws_vpc.lab.id).
resource "aws_security_group" "ec2_sg" {
  name        = "lab-ec2-sg"
  description = "Allow SSH (22) and HTTP (80) inbound traffic, plus all outbound traffic"
  vpc_id      = aws_vpc.lab.id

  # Inbound Rule 1: Allow SSH on port 22 so you can log into the server from your terminal
  ingress {
    description = "Allow SSH access"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.ssh_allowed_cidr]
  }

  # Inbound Rule 2: Allow HTTP on port 80 so any browser can open our Apache web page
  ingress {
    description = "Allow HTTP web traffic"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Inbound Rule 3: Allow Node.js web traffic on port 3000 so any browser can open our Node.js web page
  ingress {
    description = "Allow Node.js web traffic"
    from_port   = 3000
    to_port     = 3000
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Outbound Rule: Allow all outgoing traffic.
  # Important Terraform detail: AWS Console adds an "allow all outbound" rule by default,
  # but Terraform removes it unless we write this egress block. Without it, EC2 could NOT
  # reach Ubuntu package servers to download Apache during user_data!
  egress {
    description = "Allow all outbound traffic (needed for apt-get updates and DB connections)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1" # "-1" means all protocols (TCP, UDP, ICMP, etc.)
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "lab-ec2-sg"
  }
}


# --------------------------------------------------
# 9. UBUNTU AMI LOOKUP (Data Source)
# --------------------------------------------------
# A "data" block does NOT create anything—it ASKS AWS for existing information.
# Here, it finds the newest official Ubuntu 24.04 LTS image ID in our region automatically,
# so we don't have to copy-paste an AMI ID from the AWS Console.
data "aws_ami" "ubuntu" {
  most_recent = true

  # Official Canonical (Ubuntu) AWS account ID
  owners = ["099720109477"]

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}


# --------------------------------------------------
# 10. UBUNTU EC2 INSTANCE WITH APACHE USER DATA
# --------------------------------------------------
# Launches our virtual server inside our custom VPC's public subnet.
resource "aws_instance" "web" {
  # Uses the Ubuntu AMI ID found by the "data" block above
  ami = data.aws_ami.ubuntu.id

  # Hardware size (t3.micro from var.instance_type)
  instance_type = var.instance_type

  # Existing AWS key pair name (visihq-dev) so you can SSH into the instance
  key_name = var.key_name

  # Places the EC2 instance inside our public subnet (in ap-south-1a)
  subnet_id = aws_subnet.public.id

  # Explicitly gives this EC2 a public IPv4 address so we can open it in a browser
  associate_public_ip_address = true

  # Attaches our EC2 security group (allowing ports 22 and 80)
  vpc_security_group_ids = [aws_security_group.ec2_sg.id]

  # Root disk configuration (8 GiB encrypted gp3 SSD)
  root_block_device {
    volume_size = 8
    volume_type = "gp3"
    encrypted   = true
  }

  # User Data: A startup bash script that runs ONCE as root when the EC2 boots for the first time.
  # On Ubuntu, we use apt-get and install "apache2" (on Amazon Linux it would be dnf / httpd).
  user_data = <<-EOF
    #!/bin/bash
    set -euo pipefail

    # Update package list and install Apache web server
    apt-get update -y
    apt-get install -y apache2

    # Write a simple HTML page that Apache will serve on port 80
    cat > /var/www/html/index.html <<'HTML'
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="UTF-8">
      <title>Terraform VPC Lab</title>
    </head>
    <body>
      <h1>Hello from Ubuntu EC2 in test-vpc!</h1>
      <p>Created automatically using Terraform user_data.</p>
    </body>
    </html>
    HTML

    # Start Apache immediately and make sure it restarts on reboot
    systemctl enable --now apache2
  EOF

  # If you change the user_data script later, Terraform will recreate the EC2 so the new script runs
  user_data_replace_on_change = true

  tags = {
    Name = "test-web-server"
  }
}


# ==================================================
# STAGE 3: PRIVATE RDS POSTGRESQL DATABASE (PDF Steps 05, 08, 09)
# ==================================================


# --------------------------------------------------
# 11. RDS SECURITY GROUP (Virtual Firewall for Database)
# --------------------------------------------------
# Only allows PostgreSQL traffic (port 5432) coming FROM our EC2 security group.
# Nobody on the public internet can reach port 5432, even if they guess the endpoint.
resource "aws_security_group" "rds_sg" {
  name        = "rds-vpc-lab-sg"
  description = "Allow PostgreSQL (5432) only from the EC2 security group"
  vpc_id      = aws_vpc.lab.id

  # Inbound Rule: PostgreSQL (5432) -> Source = Custom -> EC2 Security Group
  # Using security_groups = [...] instead of cidr_blocks is like choosing
  # "Custom -> sg-..." in the AWS Console. Even if EC2's IP changes, access still works!
  ingress {
    description     = "Allow PostgreSQL from EC2 security group"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.ec2_sg.id]
  }

  # Standard outbound rule retained for the lab
  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "rds-vpc-lab-sg"
  }
}


# --------------------------------------------------
# 12. RDS DB SUBNET GROUP (PDF Step 08)
# --------------------------------------------------
# A DB Subnet Group tells RDS WHICH private subnets it is allowed to place our database in.
# AWS requires at least 2 subnets in 2 different Availability Zones (here: 1b and 1c),
# even for a Single-AZ database. Public subnet (1a) is left out so RDS stays private.
resource "aws_db_subnet_group" "lab" {
  name        = "lab-db-subnet-group"
  description = "Private subnets in ap-south-1b and ap-south-1c for lab PostgreSQL"
  subnet_ids  = [aws_subnet.private_db_b.id, aws_subnet.private_db_c.id]

  tags = {
    Name = "lab-db-subnet-group"
  }
}


# --------------------------------------------------
# 13. PRIVATE RDS POSTGRESQL INSTANCE (PDF Step 09)
# --------------------------------------------------
# Creates a managed PostgreSQL database inside one of our two private DB subnets.
resource "aws_db_instance" "postgres" {
  identifier = "lab-postgres" # Database name shown in AWS RDS Console

  # Database engine and server size
  engine         = "postgres"     # Uses AWS's default supported PostgreSQL version
  instance_class = "db.t4g.micro" # Small ARM-based instance (Free Tier / low-cost lab)

  # Storage settings:
  # Note: AWS RDS requires a minimum of 20 GiB for gp3 PostgreSQL (10 GiB is rejected by AWS RDS API).
  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  # Initial database and master login user
  db_name  = "labdb"
  username = "labadmin"
  password = var.db_password # Provided interactively when running plan/apply

  port = 5432

  # Network & Security: place inside our private DB subnet group and attach rds-vpc-lab-sg
  db_subnet_group_name   = aws_db_subnet_group.lab.name
  vpc_security_group_ids = [aws_security_group.rds_sg.id]

  # Keep the database completely private (no public IP) and Single-AZ for the lab
  publicly_accessible = false
  multi_az            = false

  # Lab cleanup settings: lets "terraform destroy" delete the test DB cleanly without getting blocked.
  # (In production, set skip_final_snapshot = false and deletion_protection = true.)
  skip_final_snapshot = true
  deletion_protection = false

  tags = {
    Name = "lab-postgres"
  }
}


# --------------------------------------------------
# 14. OUTPUTS (Printed in Terminal After "terraform apply")
# --------------------------------------------------
# Outputs show useful IDs/IPs once AWS creates your resources, so you don't have to hunt in the Console.

output "vpc_id" {
  description = "ID of the custom VPC created in AWS"
  value       = aws_vpc.lab.id
}

output "public_subnet_id" {
  description = "ID of the public EC2 subnet"
  value       = aws_subnet.public.id
}

output "private_db_subnet_ids" {
  description = "List of IDs for the two private RDS subnets"
  value       = [aws_subnet.private_db_b.id, aws_subnet.private_db_c.id]
}

output "internet_gateway_id" {
  description = "ID of the attached Internet Gateway"
  value       = aws_internet_gateway.lab.id
}

output "ec2_security_group_id" {
  description = "ID of the EC2 security group"
  value       = aws_security_group.ec2_sg.id
}

output "ec2_instance_id" {
  description = "ID of the Ubuntu EC2 web server"
  value       = aws_instance.web.id
}

output "ec2_public_ip" {
  description = "Public IPv4 address of the EC2 instance"
  value       = aws_instance.web.public_ip
}

output "web_url" {
  description = "Open this HTTP URL in your browser (wait ~1 minute after apply for Apache to finish installing)"
  value       = "http://${aws_instance.web.public_ip}"
}

output "ssh_command" {
  description = "Command to SSH into your Ubuntu EC2 instance (replace key path if needed)"
  value       = "ssh -i ${var.key_name}.pem ubuntu@${aws_instance.web.public_ip}"
}

output "rds_security_group_id" {
  description = "ID of the RDS security group (rds-vpc-lab-sg)"
  value       = aws_security_group.rds_sg.id
}

output "db_subnet_group_name" {
  description = "Name of the RDS DB subnet group"
  value       = aws_db_subnet_group.lab.name
}

output "rds_endpoint" {
  description = "RDS hostname and port (only reachable from inside test-vpc)"
  value       = aws_db_instance.postgres.endpoint
}

output "rds_address" {
  description = "RDS hostname without port (use this with psql -h inside EC2)"
  value       = aws_db_instance.postgres.address
}

output "rds_db_name" {
  description = "Initial PostgreSQL database name"
  value       = aws_db_instance.postgres.db_name
}

output "rds_username" {
  description = "Master PostgreSQL username"
  value       = aws_db_instance.postgres.username
}



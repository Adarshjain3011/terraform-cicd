// Load environment variables from a ".env" file into process.env
require("dotenv").config();

const express = require("express");
const { Pool } = require("pg");

const app = express();
const PORT = Number(process.env.PORT) || 3000;

// Parse incoming JSON request bodies (needed for POST /users)
app.use(express.json());

// PostgreSQL connection pool using values from .env / environment variables
const pool = new Pool({
  host: process.env.DB_HOST,
  port: Number(process.env.DB_PORT) || 5432,
  database: process.env.DB_NAME || "labdb",
  user: process.env.DB_USER || "labadmin",
  password: process.env.DB_PASSWORD,
  // AWS RDS enforces SSL/TLS by default; rejectUnauthorized: false works for quick lab testing
  ssl: process.env.DB_SSL === "false" ? false : { rejectUnauthorized: false },
});

// Create the "users" table automatically if it does not exist yet
async function initDb() {
  await pool.query(`
    CREATE TABLE IF NOT EXISTS users (
      id SERIAL PRIMARY KEY,
      name TEXT NOT NULL,
      email TEXT UNIQUE NOT NULL,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    );
  `);
}

// 1. Basic root route (checks that Express is running)
app.get("/", (req, res) => {
  res.json({
    status: "ok",
    message: "Express API is running inside test-vpc!",
  });
});

// 2. Database health check (proves EC2 can reach private RDS PostgreSQL)
app.get("/health", async (req, res) => {
  try {
    const result = await pool.query("SELECT NOW() AS db_time");
    res.json({
      status: "healthy",
      dbTime: result.rows[0].db_time,
    });
  } catch (err) {
    console.error("Database health check failed:", err.message);
    res.status(500).json({ error: "Database connection failed" });
  }
});

// 3. Create a user -> POST /users  with JSON body { "name": "...", "email": "..." }
app.get("/create-user", async (req, res) => {
  // const { name, email } = req.body || {};

  const name = req.query.name || `Demo User ${Date.now()}`;
  const email = req.query.email || `${Date.now()}@example.com`;

  if (!name || !email) {
    return res.status(400).json({ error: "Both 'name' and 'email' are required" });
  }

  try {
    const result = await pool.query(
      "INSERT INTO users (name, email) VALUES ($1, $2) RETURNING id, name, email, created_at",
      [name.trim(), email.trim().toLowerCase()]
    );
    return res.status(201).json(result.rows[0]);
  } catch (err) {
    // PostgreSQL error code 23505 = unique_violation (duplicate email)
    if (err.code === "23505") {
      return res.status(409).json({ error: "A user with that email already exists" });
    }
    console.error("POST /users failed:", err.message);
    return res.status(500).json({ error: "Failed to create user" });
  }
});

// 4. Get all users -> GET /users
app.get("/users", async (req, res) => {
  try {
    const result = await pool.query(
      "SELECT id, name, email, created_at FROM users ORDER BY id ASC"
    );
    return res.json(result.rows);
  } catch (err) {
    console.error("GET /users failed:", err.message);
    return res.status(500).json({ error: "Failed to fetch users" });
  }
});

// Initialize the table first, then start listening for HTTP requests
initDb()
  .then(() => {
    app.listen(PORT, "0.0.0.0", () => {
      console.log(`Server listening on port ${PORT}`);
    });
  })
  .catch((err) => {
    console.error("Could not connect to PostgreSQL on startup:", err.message);
    process.exit(1);
  });

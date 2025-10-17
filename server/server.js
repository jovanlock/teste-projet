const express = require("express");
const userRouter = require("./routes/user-routes");
const blogRouter = require("./routes/blog-routes");
const helmet = require("helmet");
const cors = require("cors");
require("./config/db");

const app = express();

// ⚡ CORS: autoriser uniquement le frontend
app.use(cors({
  origin: ["http://192.168.56.17:3000"], // <-- ton IP du frontend + port
  methods: ["GET", "POST", "PUT", "DELETE", "OPTIONS"],
  allowedHeaders: ["Content-Type", "Authorization"],
}));

// 🛡 Helmet pour la sécurité
app.use(helmet({
  contentSecurityPolicy: false,
  crossOriginEmbedderPolicy: false,
}));

// Middleware pour parser le JSON
app.use(express.json());

// Définir le moteur de template (si besoin pour EJS)
app.set("view engine", "ejs");

// Routes API
app.use("/api/users", userRouter);
app.use("/api/blogs", blogRouter);

// Route test API
app.use("/api", (req, res) => {
  res.send("hello");
});

// Route racine
app.get("/", (req, res) => {
  res.send("Backend running successfully!");
});

// Démarrage du serveur
const PORT = 5001;
app.listen(PORT, "0.0.0.0", () => {
  console.log(`Backend started at http://0.0.0.0:${PORT}`);
});


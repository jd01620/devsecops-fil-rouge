import os
import sqlite3

import yaml
from flask import Flask, jsonify, request

app = Flask(__name__)
app.config["SECRET_KEY"] = os.environ.get("SECRET_KEY")

PAYMENT_API_KEY = os.environ.get("PAYMENT_API_KEY")

DB = os.environ.get("CANTINE_DB", "cantine.db")


def init_db():
    conn = sqlite3.connect(DB)
    conn.execute("CREATE TABLE IF NOT EXISTS menus (day TEXT, name TEXT, price REAL)")
    conn.execute("INSERT INTO menus VALUES ('lundi', 'Lasagnes', 4.5)")
    conn.commit()
    conn.close()


@app.route("/health")
def health():
    return {"status": "ok"}


@app.route("/menus")
def menus():
    day = request.args.get("day", "lundi")
    conn = sqlite3.connect(DB)
    rows = conn.execute("SELECT name, price FROM menus WHERE day = ?", (day,)).fetchall()
    return jsonify(rows)


@app.route("/import", methods=["POST"])
def import_menus():
    data = yaml.safe_load(request.data)
    return {"imported": len(data)}


if __name__ == "__main__":
    init_db()
    # 0.0.0.0 est nécessaire : l'application tourne dans un conteneur et doit être
    # joignable via le port publié. L'exposition réelle est contrôlée par Docker/K8s.
    app.run(  # nosemgrep: python.flask.security.audit.app-run-param-config.avoid_app_run_with_bad_host
        host="0.0.0.0",
        port=5000,
        debug=os.environ.get("FLASK_DEBUG") == "1",
    )

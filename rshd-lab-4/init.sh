docker-compose down -v
docker-compose up -d


docker exec -it pg-node1 psql -U admin
CREATE ROLE replicator WITH REPLICATION LOGIN ENCRYPTED PASSWORD 'replicator';
\q


docker exec -it pg-node1 bash
cd /var/lib/postgresql/data

echo "wal_level = replica" >> postgresql.conf
echo "max_wal_senders = 10" >> postgresql.conf
echo "wal_keep_size = 64MB" >> postgresql.conf
echo "listen_addresses = '*'" >> postgresql.conf

echo "host replication replicator all trust" >> pg_hba.conf
exit

docker restart pg-node1


docker exec -it pg-node2 bash
rm -rf /var/lib/postgresql/data/*
pg_basebackup -h pg-node1 -D /var/lib/postgresql/data -U replicator -Fp -Xs -P -R
exit
docker restart pg-node2


# проверка репликации
docker exec -it pg-node1 psql -U admin -c "SELECT client_addr, state FROM pg_stat_replication;"


# тестирование node1 (пароль: admin)
docker exec -it pg-client psql -h pgbouncer -p 6432 -U admin -d mydb 

CREATE TABLE IF NOT EXISTS users (
    id SERIAL PRIMARY KEY,
    username TEXT NOT NULL,
    email TEXT UNIQUE NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);
INSERT INTO users (username, email) VALUES 
('alice', 'alice@example.com'),
('bob', 'bob@example.com');

CREATE TABLE IF NOT EXISTS orders (
    id SERIAL PRIMARY KEY,
    user_id INTEGER REFERENCES users(id),
    amount DECIMAL(10,2),
    status TEXT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);
INSERT INTO orders (user_id, amount, status) VALUES 
(1, 99.99, 'pending'),
(2, 149.50, 'shipped');

BEGIN;
INSERT INTO orders (user_id, amount, status) VALUES (1, 250.00, 'processing');
COMMIT;

# тестирование node2
docker exec -it pg-client psql -h pgbouncer -p 6432 -U admin -d mydb_replica

SELECT * FROM users;
SELECT * FROM orders;

# симуляция сбоя
docker exec -it pg-node1 bash
df -h /var/lib/postgresql/data

# либо физически заполнить нулями (долго)
dd if=/dev/zero of=diskfill1 bs=1G count=33 status=none &
dd if=/dev/zero of=diskfill2 bs=1G count=33 status=none &
# проверка занятого пространства
while true; do
  df -h /var/lib/postgresql/data
  sleep 1
done

# либо аллоцировать пространство
fallocate -l 66G /var/lib/postgresql/data/diskfill

# проверяем логи с ошибками
docker logs pg-node1 2>&1 | grep -Ei "no space|could not write|PANIC|FATAL|disk full"


# переключение на резервный сервер
docker stop pg-node1
docker exec -it pg-node2 bash
pg_ctl promote -D /var/lib/postgresql/data
exit

# проверка
docker exec -it pg-client psql -h pgbouncer -p 6432 -U admin -d mydb_replica
SELECT * FROM orders;
SELECT * FROM users;

INSERT INTO orders (user_id, amount, status) VALUES (2, 555.55, 'post-failover write');

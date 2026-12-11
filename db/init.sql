-- Teaching lab database (hardened solution branch). All rows are fictional.
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- Layer 4: the web app role is an ordinary role (no superuser, no role / database creation).
CREATE ROLE lab_shop_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
    PASSWORD 'lab_shop_app_demo_pass';

CREATE TABLE lab_products (
    product_code text PRIMARY KEY,
    title        text NOT NULL,
    price        integer NOT NULL
);

-- Customers collected over many years: members, guest buyers, newsletter-only and withdrawn.
CREATE TABLE lab_customers (
    customer_id                bigserial PRIMARY KEY,
    member_no                  text UNIQUE,
    customer_kind              text NOT NULL,
    full_name                  text,
    postal_code                text,
    address                    text,
    phone                      text,
    fax                        text,
    email                      text NOT NULL,
    gender                     text,
    birth_date                 date,
    company                    text,
    department                 text,
    login_id                   text,
    password_hash              text,
    last_billed_amount         integer,
    joined_at                  timestamptz,
    left_at                    timestamptz,
    newsletter_subscribed_at   timestamptz,
    newsletter_unsubscribed_at timestamptz,
    created_at                 timestamptz NOT NULL DEFAULT now()
);

-- Orders keep no card data at all (the payment API only checks the card fields' format).
CREATE TABLE lab_orders (
    order_id     bigserial PRIMARY KEY,
    order_no     text NOT NULL UNIQUE,
    product_code text NOT NULL REFERENCES lab_products (product_code),
    amount       integer NOT NULL,
    device       text NOT NULL,
    created_at   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE security_alerts (
    alert_id   bigserial PRIMARY KEY,
    alert_kind text NOT NULL,
    target_ref text NOT NULL,
    detail     text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO lab_products (product_code, title, price) VALUES
    ('LAB-PEN-001', 'デモ用ボールペン（架空）', 3300);

INSERT INTO lab_customers
    (member_no, customer_kind, full_name, postal_code, address, phone, fax, email, gender, birth_date,
     company, department, login_id, password_hash, last_billed_amount, joined_at, left_at,
     newsletter_subscribed_at, newsletter_unsubscribed_at)
VALUES
    ('M-000101', 'member', '山田 太郎', '000-0001', '東京都サンプル区みほん町1-1-1', '090-0000-0011', '03-0000-0011',
     'taro.yamada@example.invalid', '男性', '1985-04-01', 'サンプル商事（架空）', '総務部', 'lab_yamada',
     crypt('lab-demo-pass-0011', gen_salt('bf', 8)), 3300, '2009-05-10 10:00+09', NULL, '2009-05-10 10:00+09', NULL),
    ('M-000102', 'member', '佐藤 花子', '000-0002', '東京都サンプル区みほん町2-2-2', '090-0000-0012', NULL,
     'hanako.sato@example.invalid', '女性', '1990-08-15', NULL, NULL, 'lab_sato',
     crypt('lab-demo-pass-0012', gen_salt('bf', 8)), 5500, '2015-02-01 09:30+09', NULL, NULL, NULL),
    (NULL, 'guest', '鈴木 一郎', '000-0003', '東京都サンプル区みほん町3-3-3', '090-0000-0013', NULL,
     'ichiro.suzuki@example.invalid', NULL, NULL, 'みほん工業（架空）', '経理部', NULL,
     NULL, 2200, NULL, NULL, NULL, NULL),
    (NULL, 'newsletter', NULL, NULL, NULL, NULL, NULL,
     'misaki.takahashi@example.invalid', NULL, NULL, NULL, NULL, NULL,
     NULL, NULL, NULL, NULL, '2020-11-01 12:00+09', NULL),
    ('M-000105', 'withdrawn', '田中 健太', '000-0005', '東京都サンプル区みほん町5-5-5', '090-0000-0015', NULL,
     'kenta.tanaka@example.invalid', '男性', '1978-12-24', NULL, NULL, 'lab_tanaka',
     crypt('lab-demo-pass-0015', gen_salt('bf', 8)), 1100, '2008-07-01 15:00+09', '2019-03-31 18:00+09',
     '2008-07-01 15:00+09', '2019-03-31 18:00+09'),
    ('M-000106', 'member', '伊藤 彩', '000-0006', '東京都サンプル区みほん町6-6-6', '090-0000-0016', '03-0000-0016',
     'aya.ito@example.invalid', '女性', '1995-01-20', 'デモ設計事務所（架空）', '企画課', 'lab_ito',
     crypt('lab-demo-pass-0016', gen_salt('bf', 8)), 8800, '2026-06-01 11:00+09', NULL, '2026-06-01 11:00+09', NULL);

-- Layer 4: least privilege. The app may read the product list and INSERT only the columns it
-- needs. It can not read, COPY, UPDATE or DELETE customers, orders or alerts.
REVOKE ALL ON DATABASE lab_shop FROM PUBLIC;
GRANT CONNECT ON DATABASE lab_shop TO lab_shop_app;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO lab_shop_app;
GRANT SELECT ON lab_products TO lab_shop_app;
GRANT INSERT (order_no, product_code, amount, device) ON lab_orders TO lab_shop_app;
GRANT INSERT (email, customer_kind, newsletter_subscribed_at) ON lab_customers TO lab_shop_app;
GRANT INSERT (alert_kind, target_ref, detail) ON security_alerts TO lab_shop_app;
GRANT USAGE ON SEQUENCE lab_orders_order_id_seq, lab_customers_customer_id_seq, security_alerts_alert_id_seq
    TO lab_shop_app;

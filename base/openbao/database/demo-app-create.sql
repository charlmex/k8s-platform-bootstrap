SET LOCAL ROLE openbao_users;
CREATE ROLE "{{name}}" WITH LOGIN PASSWORD '{{password}}' VALID UNTIL '{{expiration}}' IN ROLE app;
ALTER ROLE "{{name}}" SET role = 'app';

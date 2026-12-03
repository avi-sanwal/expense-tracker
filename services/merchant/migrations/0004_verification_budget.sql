CREATE TABLE verification_budget (
  key TEXT PRIMARY KEY NOT NULL,
  day INTEGER NOT NULL CHECK(typeof(day) = 'integer' AND day >= 0),
  count INTEGER NOT NULL CHECK(typeof(count) = 'integer' AND count > 0)
);

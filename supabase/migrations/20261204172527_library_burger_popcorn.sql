-- Two more ready-made objects to pick for a drop: a burger and a tub of popcorn.
-- Their files are in public/library/ (made by scripts/library/import-models.mjs).
insert into public.library_objects (id, name) values
  ('burger', 'Burger'),
  ('popcorn', 'Popcorn')
on conflict (id) do nothing;

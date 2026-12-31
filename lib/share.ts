/** What a share link opens (the lyte_open_share database function): the deal, and who sent it. */
export type SharedDeal = {
  code: string;
  dropId: string;
  from: string;
  drop: {
    id: string;
    title: string;
    description?: string;
    placement: { lat: number; lng: number };
    owner: { name: string };
    offer?: { savings?: string | null; terms?: string | null } | null;
  } | null;
};

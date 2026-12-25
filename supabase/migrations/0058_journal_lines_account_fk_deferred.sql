-- Deleting a client removes its accounts and its journal entries in one statement. The check that an account
-- still has journal lines must wait until the whole delete is finished, otherwise any client with entries
-- could not be deleted (found Dec 25 2026). Deleting a single account that is still used is still refused.
alter table public.journal_lines alter constraint journal_lines_account_id_fkey deferrable initially deferred;

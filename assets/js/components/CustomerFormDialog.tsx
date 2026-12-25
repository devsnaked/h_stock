import * as React from "react";
import { useForm } from "@inertiajs/react";
import { Button } from "@/components/ui/button";
import { Input, Textarea } from "@/components/ui/input";
import { Field } from "@/components/ui/label";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { fieldErrors } from "@/lib/errors";
import type { CustomerOption } from "@/types";

/**
 * Cadastro (sem `customer`) ou edição do cliente, numa folha. Criar leva o
 * servidor a redirecionar para a ficha nova; editar volta para a mesma.
 */
export const CustomerFormDialog: React.FC<{
  customer?: CustomerOption;
  trigger: React.ReactNode;
}> = ({ customer, trigger }) => {
  const [open, setOpen] = React.useState(false);
  const form = useForm({
    name: customer?.name ?? "",
    phone: customer?.phone ?? "",
    note: customer?.note ?? "",
  });
  const { data, setData, processing } = form;
  const errors = fieldErrors(form.errors);

  // Reabrir parte do que está salvo, não do rascunho abandonado.
  React.useEffect(() => {
    if (!open) return;
    form.setData({
      name: customer?.name ?? "",
      phone: customer?.phone ?? "",
      note: customer?.note ?? "",
    });
    form.clearErrors();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open]);

  const submit = (event: React.FormEvent) => {
    event.preventDefault();
    const options = { preserveScroll: true, onSuccess: () => setOpen(false) };

    if (customer) form.put(`/clientes/${customer.id}`, options);
    else form.post("/clientes", options);
  };

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>{trigger}</DialogTrigger>

      <DialogContent className="max-h-[90dvh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>{customer ? "Editar cliente" : "Novo cliente"}</DialogTitle>
          <DialogDescription>Telefone e observação são opcionais.</DialogDescription>
        </DialogHeader>

        <form className="space-y-4" onSubmit={submit}>
          <Field label="Nome" htmlFor="customer-name" error={errors.name ?? errors.form}>
            <Input
              id="customer-name"
              required
              value={data.name}
              onChange={(e) => setData("name", e.target.value)}
            />
          </Field>

          <Field label="Telefone" htmlFor="customer-phone" error={errors.phone}>
            <Input
              id="customer-phone"
              type="tel"
              inputMode="tel"
              autoComplete="off"
              placeholder="(11) 91234-5678"
              value={data.phone}
              onChange={(e) => setData("phone", e.target.value)}
            />
          </Field>

          <Field label="Observação" htmlFor="customer-note" error={errors.note}>
            <Textarea
              id="customer-note"
              rows={2}
              value={data.note}
              onChange={(e) => setData("note", e.target.value)}
            />
          </Field>

          <DialogFooter>
            <Button type="submit" className="h-11 w-full" disabled={processing}>
              {customer ? "Salvar" : "Cadastrar"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
};

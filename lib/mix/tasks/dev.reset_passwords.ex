defmodule Mix.Tasks.Dev.ResetPasswords do
  @shortdoc "Põe a senha de todos os usuários em Pass@123! e lista quem existe"

  @moduledoc """
  Troca a senha de **todos** os usuários pela senha do exemplo
  (`Core.Demo.password/0`, `Pass@123!`) e mostra a tabela de quem existe.

      mix dev.reset_passwords

  Existe para o banco de produção trazido pelo `./restore-dev.sh`: as senhas
  de lá ninguém aqui sabe, e sem elas o dev não entra. Passa pela mesma
  `set_password` do admin, então o hash é o da strategy e as sessões abertas
  caem como em qualquer troca de senha. O 2FA fica como veio — a coluna diz
  quem tem.

  **Só roda fora de produção.**
  """
  use Mix.Task

  alias Core.Accounts.User

  @roles [admin: "admin", viewer: "visualizador", employee: "funcionário", driver: "entregador"]

  @impl Mix.Task
  def run(_args) do
    if Mix.env() == :prod do
      Mix.raise("mix dev.reset_passwords não roda em produção — trocaria a senha de todo mundo.")
    end

    Mix.Task.run("app.start")

    password = Core.Demo.password()

    users =
      Ash.read!(User, authorize?: false)
      |> Enum.sort_by(&{role_order(&1.role), to_string(&1.nickname)})
      |> Enum.map(&User.set_password!(&1, password, password, authorize?: false))

    print_table(users)
    Mix.shell().info("\n#{length(users)} usuário(s), todos com a senha #{password}")
  end

  defp role_order(role), do: Enum.find_index(@roles, fn {r, _} -> r == role end)

  defp print_table(users) do
    header = ["Nickname", "Nome", "Perfil", "Ativo", "2FA"]

    rows =
      Enum.map(users, fn user ->
        [
          to_string(user.nickname),
          user.name,
          Keyword.fetch!(@roles, user.role),
          yes_no(user.active),
          yes_no(not is_nil(user.totp_confirmed_at))
        ]
      end)

    # `String.length`, não `byte_size`: "funcionário" tem acento e desalinharia.
    widths =
      [header | rows]
      |> Enum.zip_with(& &1)
      |> Enum.map(fn column -> column |> Enum.map(&String.length/1) |> Enum.max() end)

    line = fn cells ->
      cells
      |> Enum.zip_with(widths, &String.pad_trailing/2)
      |> Enum.join("  ")
      |> String.trim_trailing()
    end

    Mix.shell().info(line.(header))
    Mix.shell().info(widths |> Enum.map(&String.duplicate("-", &1)) |> Enum.join("  "))
    Enum.each(rows, &Mix.shell().info(line.(&1)))
  end

  defp yes_no(true), do: "sim"
  defp yes_no(false), do: "não"
end

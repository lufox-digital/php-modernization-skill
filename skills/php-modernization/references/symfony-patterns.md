<!-- SPDX-License-Identifier: CC-BY-SA-4.0 -->
<!-- SPDX-FileCopyrightText: Lufox Digital GmbH -->

# Modern Symfony Patterns

## Dependency Injection

### Constructor Injection (Preferred)

```php
<?php

declare(strict_types=1);

namespace App\Service;

use Psr\Log\LoggerInterface;
use Symfony\Contracts\HttpClient\HttpClientInterface;

final class PaymentService
{
    public function __construct(
        private readonly PaymentGatewayInterface $gateway,
        private readonly OrderRepository $orderRepository,
        private readonly LoggerInterface $logger,
        private readonly HttpClientInterface $httpClient,
        private readonly string $apiKey,  // Injected via services.yaml
        private readonly int $maxRetries = 3,
    ) {}

    public function processPayment(Order $order): PaymentResult
    {
        $this->logger->info('Processing payment', ['orderId' => $order->getId()]);

        return $this->gateway->charge(
            $order->getTotal(),
            $order->getCurrency()
        );
    }
}
```

### Services Configuration (PHP)

```php
<?php
// config/services.php

use App\Service\PaymentService;
use Symfony\Component\DependencyInjection\Loader\Configurator\ContainerConfigurator;

return static function (ContainerConfigurator $container): void {
    $services = $container->services()
        ->defaults()
            ->autowire()
            ->autoconfigure()
            ->bind('$projectDir', '%kernel.project_dir%');

    // Auto-register services
    $services->load('App\\', '../src/')
        ->exclude('../src/{DependencyInjection,Entity,Kernel.php}');

    // Manual service configuration
    $services->set(PaymentService::class)
        ->arg('$apiKey', '%env(PAYMENT_API_KEY)%')
        ->arg('$maxRetries', '%payment.max_retries%');

    // Tagged services
    $services->set(EmailNotifier::class)
        ->tag('app.notifier', ['priority' => 100]);

    $services->set(SlackNotifier::class)
        ->tag('app.notifier', ['priority' => 50]);

    // Service alias
    $services->alias(PaymentGatewayInterface::class, StripeGateway::class);
};
```

### Service Subscribers

```php
<?php

declare(strict_types=1);

namespace App\EventSubscriber;

use Symfony\Component\EventDispatcher\EventSubscriberInterface;
use Symfony\Component\HttpKernel\Event\ExceptionEvent;
use Symfony\Component\HttpKernel\Event\RequestEvent;
use Symfony\Component\HttpKernel\KernelEvents;

final class ApiSubscriber implements EventSubscriberInterface
{
    public function __construct(
        private readonly LoggerInterface $logger,
    ) {}

    public static function getSubscribedEvents(): array
    {
        return [
            KernelEvents::REQUEST => ['onKernelRequest', 10],
            KernelEvents::EXCEPTION => ['onKernelException', 0],
        ];
    }

    public function onKernelRequest(RequestEvent $event): void
    {
        if (!$event->isMainRequest()) {
            return;
        }

        $request = $event->getRequest();

        // Add request ID for tracing
        if (!$request->headers->has('X-Request-ID')) {
            $request->headers->set('X-Request-ID', uuid_create());
        }
    }

    public function onKernelException(ExceptionEvent $event): void
    {
        $this->logger->error('Unhandled exception', [
            'exception' => $event->getThrowable(),
            'request' => $event->getRequest()->getPathInfo(),
        ]);
    }
}
```

### Wrapping a `final` service — compose, don't `->decorate()`

To intercept a `final` upstream service that belongs to a **tagged service
collection**, do not use Symfony's `->decorate()`. Decoration leaves the inner
service registered, so with a tagged collection **both** the inner (decorated)
and outer (decorator) service carry the tag — the collection receives the
service twice, and that duplicate registration can break the consumer (observed
on PHP 8.1 with a `phpdoc.guides.directive`-tagged collection).

`final` also rules out subclassing. Compose instead: inject the upstream service
into your wrapper and delegate to it, then in a compiler pass clear the
upstream's tag so only the wrapper stays in the collection.

```php
<?php

declare(strict_types=1);

namespace App\Guides\Directive;

final class MyDirective extends BaseDirective
{
    public function __construct(
        private readonly UpstreamDirective $inner,
        private readonly LoggerInterface $logger,
    ) {
    }

    public function process(BlockContext $blockContext, Directive $directive): ?Node
    {
        // intercept / adjust, then delegate
        return $this->inner->process($blockContext, $directive);
    }
}
```

Clear the tag on the upstream definition in a compiler pass so only the wrapper
is registered for the collection:

```php
// CompilerPassInterface::process()
if ($container->has(UpstreamDirective::class)) {
    // findDefinition() resolves aliases; getDefinition() would throw on one
    $container->findDefinition(UpstreamDirective::class)
        ->clearTag('phpdoc.guides.directive');
}
```

`clearTag()` removes only that tag; the upstream service stays in the container,
so it remains injectable here and for any other consumer. Prefer it over
`removeDefinition()`, which deletes the service outright and breaks anything else
that injects it. For a non-`final` service not in a tagged collection, plain
`->decorate()` is fine.

## Attribute-Based Routing

```php
<?php

declare(strict_types=1);

namespace App\Controller;

use Symfony\Bundle\FrameworkBundle\Controller\AbstractController;
use Symfony\Component\HttpFoundation\JsonResponse;
use Symfony\Component\HttpFoundation\Request;
use Symfony\Component\HttpFoundation\Response;
use Symfony\Component\Routing\Attribute\Route;

#[Route('/api/v1/users', name: 'api_users_')]
final class UserController extends AbstractController
{
    public function __construct(
        private readonly UserService $userService,
    ) {}

    #[Route('', name: 'list', methods: ['GET'])]
    public function list(Request $request): JsonResponse
    {
        $page = $request->query->getInt('page', 1);
        $limit = $request->query->getInt('limit', 20);

        return $this->json(
            $this->userService->getPaginated($page, $limit)
        );
    }

    #[Route('/{id}', name: 'show', methods: ['GET'], requirements: ['id' => '\d+'])]
    public function show(int $id): JsonResponse
    {
        $user = $this->userService->find($id);

        if ($user === null) {
            throw $this->createNotFoundException('User not found');
        }

        return $this->json($user);
    }

    #[Route('', name: 'create', methods: ['POST'])]
    public function create(Request $request): JsonResponse
    {
        $data = $request->toArray();
        $user = $this->userService->create($data);

        return $this->json($user, Response::HTTP_CREATED);
    }

    #[Route('/{id}', name: 'update', methods: ['PUT', 'PATCH'])]
    public function update(int $id, Request $request): JsonResponse
    {
        $user = $this->userService->update($id, $request->toArray());
        return $this->json($user);
    }

    #[Route('/{id}', name: 'delete', methods: ['DELETE'])]
    public function delete(int $id): Response
    {
        $this->userService->delete($id);
        return new Response(null, Response::HTTP_NO_CONTENT);
    }
}
```

## Form Types

```php
<?php

declare(strict_types=1);

namespace App\Form;

use App\Entity\User;
use App\Enum\UserRole;
use Symfony\Component\Form\AbstractType;
use Symfony\Component\Form\Extension\Core\Type\ChoiceType;
use Symfony\Component\Form\Extension\Core\Type\EmailType;
use Symfony\Component\Form\Extension\Core\Type\PasswordType;
use Symfony\Component\Form\Extension\Core\Type\RepeatedType;
use Symfony\Component\Form\Extension\Core\Type\TextType;
use Symfony\Component\Form\FormBuilderInterface;
use Symfony\Component\OptionsResolver\OptionsResolver;
use Symfony\Component\Validator\Constraints as Assert;

final class UserType extends AbstractType
{
    public function buildForm(FormBuilderInterface $builder, array $options): void
    {
        $builder
            ->add('email', EmailType::class, [
                'label' => 'Email Address',
                'constraints' => [
                    new Assert\NotBlank(),
                    new Assert\Email(),
                ],
            ])
            ->add('name', TextType::class, [
                'label' => 'Full Name',
                'constraints' => [
                    new Assert\NotBlank(),
                    new Assert\Length(min: 2, max: 100),
                ],
            ])
            ->add('role', ChoiceType::class, [
                'choices' => UserRole::cases(),
                'choice_label' => fn(UserRole $role): string => $role->label(),
                'choice_value' => fn(?UserRole $role): string => $role?->value ?? '',
            ]);

        if ($options['include_password']) {
            $builder->add('plainPassword', RepeatedType::class, [
                'type' => PasswordType::class,
                'mapped' => false,
                'first_options' => ['label' => 'Password'],
                'second_options' => ['label' => 'Confirm Password'],
                'constraints' => [
                    new Assert\NotBlank(),
                    new Assert\Length(min: 8),
                ],
            ]);
        }
    }

    public function configureOptions(OptionsResolver $resolver): void
    {
        $resolver->setDefaults([
            'data_class' => User::class,
            'include_password' => true,
        ]);

        $resolver->setAllowedTypes('include_password', 'bool');
    }
}
```

## Messenger (Async Processing)

### Message Definition

```php
<?php

declare(strict_types=1);

namespace App\Message;

final readonly class SendEmailMessage
{
    public function __construct(
        public string $recipient,
        public string $subject,
        public string $template,
        public array $context = [],
    ) {}
}

final readonly class ProcessOrderMessage
{
    public function __construct(
        public int $orderId,
        public bool $sendNotification = true,
    ) {}
}
```

### Message Handler

```php
<?php

declare(strict_types=1);

namespace App\MessageHandler;

use App\Message\SendEmailMessage;
use Symfony\Component\Mailer\MailerInterface;
use Symfony\Component\Messenger\Attribute\AsMessageHandler;
use Symfony\Component\Mime\Email;
use Twig\Environment;

#[AsMessageHandler]
final class SendEmailMessageHandler
{
    public function __construct(
        private readonly MailerInterface $mailer,
        private readonly Environment $twig,
    ) {}

    public function __invoke(SendEmailMessage $message): void
    {
        $html = $this->twig->render($message->template, $message->context);

        $email = (new Email())
            ->to($message->recipient)
            ->subject($message->subject)
            ->html($html);

        $this->mailer->send($email);
    }
}
```

### Dispatching Messages

```php
<?php

declare(strict_types=1);

namespace App\Service;

use App\Message\SendEmailMessage;
use Symfony\Component\Messenger\MessageBusInterface;
use Symfony\Component\Messenger\Stamp\DelayStamp;

final class NotificationService
{
    public function __construct(
        private readonly MessageBusInterface $bus,
    ) {}

    public function sendWelcomeEmail(User $user): void
    {
        $this->bus->dispatch(new SendEmailMessage(
            recipient: $user->getEmail(),
            subject: 'Welcome!',
            template: 'emails/welcome.html.twig',
            context: ['user' => $user],
        ));
    }

    public function sendDelayedReminder(User $user): void
    {
        // Send after 1 hour delay
        $this->bus->dispatch(
            new SendEmailMessage(
                recipient: $user->getEmail(),
                subject: 'Reminder',
                template: 'emails/reminder.html.twig',
            ),
            [new DelayStamp(3600000)]  // milliseconds
        );
    }
}
```

## Skip a Repeated Setup Only When Every Value Matches

A guard that skips a block has to compare every value that the block writes. This one
compares one value and skips two:

```php
// Wrong: `user` keeps its old value when a caller changed only the user
if (($twig->getGlobals()['env'] ?? null) === $env) {
    return;
}
$twig->addGlobal('env', $env);
$twig->addGlobal('user', $user);
```

Compare `env` and `user`, or leave the guard out.

## Spawning a PHP subprocess (`Process` component)

`\PHP_BINARY` is an **empty string under a non-CLI SAPI** (Apache `mod_php`,
PHP-FPM). It only resolves to the interpreter path under the CLI SAPI. So
`new Process([\PHP_BINARY, $script, ...])` works from a console command, a
cron job, or CI, but throws from any web entry point:

```
ValueError: First element must contain a non-empty program name
  at Symfony\Component\Process\Process::__construct()
```

The trap is that the CLI paths — the ones you test — pass, while the web path
fails only in production. Resolve the executable with `PhpExecutableFinder`
instead of reading the constant directly:

```php
<?php

declare(strict_types=1);

use Symfony\Component\Process\PhpExecutableFinder;
use Symfony\Component\Process\Process;

// find(false): do NOT append server-API arguments — we want the bare binary.
// Under CLI this returns \PHP_BINARY; under a web SAPI it falls through to
// PHP_BINDIR/php (e.g. /usr/local/bin/php in the php:*-apache image).
$php = (new PhpExecutableFinder())->find(false);

if (false === $php) {
    throw new \RuntimeException('Could not locate the PHP CLI binary.');
}

$args = [$script, '--shard', '1/4'];  // whatever the script needs
$process = new Process([$php, ...$args]);
$process->mustRun();
```

`find(false)` returns `\PHP_BINARY` under CLI, so console/cron/CI behaviour is
unchanged; it only differs where the constant would have been empty. Handle the
`false` return — a container without a CLI binary on `PATH` is a real
possibility. Never hardcode `/usr/bin/php`: the path varies across base images.

## Time Limit for a Call to Another System

A web request that calls another system has to end that call itself, before PHP ends the request. Count the limit
from the start of the request, not only from the start of the call. A second request of the same session first waits
in `session_start()` until the first one ends: the `files` handler locks the session, and so does `PdoSessionHandler`
with its default settings.

The build decides whether PHP counts this wait for `max_execution_time`. `php -i` shows it, for php-fpm
`php-fpm -i`:

| Zend Max Execution Timers | PHP counts | Waiting for the session, `sleep()`, a slow answer |
|---|---|---|
| `enabled` (default of thread-safe builds on Linux since PHP 8.3) | elapsed time | counts |
| `disabled`, on Linux | CPU time | does not count |

Measured with php-fpm, the `files` handler and `max_execution_time = 4`: the second request waited 2.5 seconds in
`session_start()` and then 2 seconds in `sleep()`. PHP 8.6.1 with the timers ended it after 4.0 seconds with `Maximum
execution time of 4 seconds exceeded`. PHP 8.4.29 without them answered after 4.5 seconds.

**Rule:** the call ends at the earlier of two moments: now plus the limit of the call, or the start of the main
request plus a limit below `max_execution_time`.

```php
<?php

declare(strict_types=1);

namespace App\Service;

use Symfony\Component\HttpFoundation\RequestStack;
use Symfony\Contracts\HttpClient\HttpClientInterface;

final class RemoteBookingNotTried extends \RuntimeException {}

final readonly class RemoteBooking
{
    private const CALL_LIMIT = 20.0;

    // max_execution_time is 30: 5 seconds stay for the work after the call.
    private const REQUEST_LIMIT = 25.0;

    public function __construct(
        private HttpClientInterface $client,
        private RequestStack $requestStack,
    ) {}

    public function save(array $entry): int
    {
        $now = microtime(true);
        $start = $this->requestStack->getMainRequest()?->server->get('REQUEST_TIME_FLOAT') ?? $now;
        $seconds = min(self::CALL_LIMIT, (float) $start + self::REQUEST_LIMIT - $now);

        if ($seconds < 1.0) {
            throw new RemoteBookingNotTried('No time left for the call, nothing was sent.');
        }

        return $this->client->request('POST', 'https://remote.example/bookings', [
            'json' => $entry,
            'max_duration' => $seconds,
        ])->getStatusCode();
    }
}
```

- Use `max_duration`. The option `timeout` limits only the time without any data. A `max_duration` of 0 or less means no
  limit, so refuse the call before the value gets there.
- `max_duration` does not limit the look-up of the host name. When the DNS servers do not answer, curl waits for its
  resolver, at the latest when PHP releases the response and the client: a limit of 5 seconds took 20 seconds (curl
  8.14.1 and 8.18.0). With `CurlHttpClient`, the option `'extra' => ['curl' => [\CURLOPT_QUICK_EXIT => true]]` brought it
  to 5.0 seconds. `extra.curl` needs Symfony 5.2 or later. The constant needs PHP 8.3 or later, built with curl 7.87 or
  later, so ask `\defined('CURLOPT_QUICK_EXIT')` first. The price: curl then leaves its resolver thread behind, which
  lives on for some seconds in a process that goes on running. `NoPrivateNetworkHttpClient` looks the name up itself
  with the DNS functions of PHP before curl starts, and neither `max_duration` nor this option limits that.
- Compute the seconds again before each call. All calls of one request share its limit.
- A call that ran into the limit can still have worked on the other side. Tell the user that, and do not repeat a
  write blindly.
- Keep the rule on a build that counts CPU time too: `request_terminate_timeout` of php-fpm and the timeout of a proxy
  count elapsed time.
- In a worker that serves many requests (FrankenPHP worker mode, Swoole), check first that `REQUEST_TIME_FLOAT` is the
  start of the current request.
- The rule does not help when the wait for the session alone is longer than `max_execution_time`. PHP reports the
  error then as soon as it has the lock (measured: after 6.5 seconds with a limit of 4).

**Test it with two requests of one session**, on the build that runs in production. The first one holds the session. The
second one starts meanwhile and calls a stub that answers only after `max_execution_time`. The second one has to end
with the answer of your code and not with the error of PHP: at about the limit of the request (allow half a second), or,
when the wait alone is longer than that, as soon as it has the session.

- The second request has to wait longer than `max_execution_time` minus the limit of the call, and shorter than
  `max_execution_time`. In the example that is between 10 and 30 seconds. A shorter wait passes without the rule too.
  From 24 seconds on, the code refuses the call instead of ending it.
- Run the test once with `max_duration` fixed at the limit of the call. On a build with the timers, the error of PHP has
  to come. On a build that counts CPU time it does not come, and the second request takes longer than the limit of the
  request.

**The other way** is to release the session before the call:

```php
$session = $request->getSession();
if ($session->isStarted()) {
    $session->save();
}
```

The price: requests of one login then run at the same time, so two clicks on "Save" reach your code together. The next
access to the session in the same request locks it again.

## Security Configuration

```php
<?php
// config/packages/security.php

use App\Entity\User;
use Symfony\Component\Security\Core\User\PasswordAuthenticatedUserInterface;
use Symfony\Config\SecurityConfig;

return static function (SecurityConfig $security): void {
    $security->passwordHasher(PasswordAuthenticatedUserInterface::class)
        ->algorithm('auto');

    $security->provider('app_user_provider')
        ->entity()
            ->class(User::class)
            ->property('email');

    $security->firewall('dev')
        ->pattern('^/(_(profiler|wdt)|css|images|js)/')
        ->security(false);

    $security->firewall('main')
        ->lazy(true)
        ->provider('app_user_provider')
        ->customAuthenticators([ApiTokenAuthenticator::class])
        ->logout()
            ->path('app_logout');

    $security->accessControl()
        ->path('^/api/admin')
        ->roles(['ROLE_ADMIN']);

    $security->accessControl()
        ->path('^/api')
        ->roles(['ROLE_USER']);
};
```

## Custom Voters

```php
<?php

declare(strict_types=1);

namespace App\Security\Voter;

use App\Entity\Post;
use App\Entity\User;
use Symfony\Component\Security\Core\Authentication\Token\TokenInterface;
use Symfony\Component\Security\Core\Authorization\Voter\Voter;

final class PostVoter extends Voter
{
    public const VIEW = 'view';
    public const EDIT = 'edit';
    public const DELETE = 'delete';

    protected function supports(string $attribute, mixed $subject): bool
    {
        return $subject instanceof Post
            && in_array($attribute, [self::VIEW, self::EDIT, self::DELETE], true);
    }

    protected function voteOnAttribute(string $attribute, mixed $subject, TokenInterface $token): bool
    {
        $user = $token->getUser();

        if (!$user instanceof User) {
            return false;
        }

        /** @var Post $post */
        $post = $subject;

        return match($attribute) {
            self::VIEW => $this->canView($post, $user),
            self::EDIT => $this->canEdit($post, $user),
            self::DELETE => $this->canDelete($post, $user),
            default => false,
        };
    }

    private function canView(Post $post, User $user): bool
    {
        return $post->isPublished() || $this->canEdit($post, $user);
    }

    private function canEdit(Post $post, User $user): bool
    {
        return $post->getAuthor() === $user || $user->hasRole('ROLE_EDITOR');
    }

    private function canDelete(Post $post, User $user): bool
    {
        return $post->getAuthor() === $user || $user->hasRole('ROLE_ADMIN');
    }
}
```

## Doctrine Entity Example

```php
<?php

declare(strict_types=1);

namespace App\Entity;

use App\Enum\UserRole;
use App\Repository\UserRepository;
use Doctrine\Common\Collections\ArrayCollection;
use Doctrine\Common\Collections\Collection;
use Doctrine\DBAL\Types\Types;
use Doctrine\ORM\Mapping as ORM;
use Symfony\Component\Security\Core\User\PasswordAuthenticatedUserInterface;
use Symfony\Component\Security\Core\User\UserInterface;

#[ORM\Entity(repositoryClass: UserRepository::class)]
#[ORM\Table(name: 'users')]
#[ORM\HasLifecycleCallbacks]
class User implements UserInterface, PasswordAuthenticatedUserInterface
{
    #[ORM\Id]
    #[ORM\GeneratedValue]
    #[ORM\Column]
    private ?int $id = null;

    #[ORM\Column(length: 180, unique: true)]
    private string $email;

    #[ORM\Column]
    private string $password;

    #[ORM\Column(length: 100)]
    private string $name;

    #[ORM\Column(type: Types::STRING, enumType: UserRole::class)]
    private UserRole $role = UserRole::USER;

    #[ORM\Column(type: Types::DATETIME_IMMUTABLE)]
    private \DateTimeImmutable $createdAt;

    #[ORM\Column(type: Types::DATETIME_IMMUTABLE, nullable: true)]
    private ?\DateTimeImmutable $updatedAt = null;

    /** @var Collection<int, Post> */
    #[ORM\OneToMany(targetEntity: Post::class, mappedBy: 'author')]
    private Collection $posts;

    public function __construct()
    {
        $this->posts = new ArrayCollection();
        $this->createdAt = new \DateTimeImmutable();
    }

    #[ORM\PreUpdate]
    public function onPreUpdate(): void
    {
        $this->updatedAt = new \DateTimeImmutable();
    }

    public function getId(): ?int
    {
        return $this->id;
    }

    public function getEmail(): string
    {
        return $this->email;
    }

    public function setEmail(string $email): self
    {
        $this->email = $email;
        return $this;
    }

    public function getUserIdentifier(): string
    {
        return $this->email;
    }

    public function getRoles(): array
    {
        return [$this->role->value];
    }

    public function getPassword(): string
    {
        return $this->password;
    }

    public function setPassword(string $password): self
    {
        $this->password = $password;
        return $this;
    }

    public function eraseCredentials(): void
    {
        // Clear sensitive data if stored
    }

    /**
     * @return Collection<int, Post>
     */
    public function getPosts(): Collection
    {
        return $this->posts;
    }
}
```
